// SPDX-License-Identifier: GPL-2.0-or-later
// Copyright (C) 2026 Dirk Tostmann <tostmann@gmail.com> and contributors (bmcond)
// Copyright (C) 2025 Alexander Reinert (piVCCU)

package loop

import (
	"context"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"rfbridge/internal/clock"
	"rfbridge/internal/logx"
	"rfbridge/internal/pty"
	"rfbridge/internal/stats"
)

// Config of the loop endpoint.
type Config struct {
	Socket           string // AF_UNIX SOCK_SEQPACKET socket multimacd connects to
	Links            string // directory for the slave links; must exist
	Clock            clock.Clock
	Log              *logx.Logger
	Stats            *stats.Loop
	Pin              func()        // optional: called first in every I/O goroutine (priority)
	MaxChannels      int           // default MaxChannels
	HandshakeTimeout time.Duration // time a new connection has for its 'C' message; default 5 s
}

// Server accepts connections and runs one channel per connection.
type Server struct {
	cfg Config
	mu  sync.Mutex
	// active holds the names in use, from the 'C' message until the channel is fully gone.
	active map[string]*channel
	conns  map[*net.UnixConn]struct{}
	ln     *net.UnixListener
	wg     sync.WaitGroup
}

func New(cfg Config) *Server {
	if cfg.Clock == nil {
		cfg.Clock = clock.Real{}
	}
	if cfg.MaxChannels <= 0 || cfg.MaxChannels > MaxChannels {
		cfg.MaxChannels = MaxChannels
	}
	if cfg.HandshakeTimeout <= 0 {
		cfg.HandshakeTimeout = 5 * time.Second
	}
	if cfg.Stats == nil {
		cfg.Stats = stats.NewLoop()
	}
	if cfg.Pin == nil {
		cfg.Pin = func() {}
	}
	return &Server{cfg: cfg, active: map[string]*channel{}, conns: map[*net.UnixConn]struct{}{}}
}

// Start listens on the socket and serves in the background until ctx ends. A stale socket file
// is replaced; any other file at the path is refused.
func (s *Server) Start(ctx context.Context) error {
	if fi, err := os.Stat(s.cfg.Links); err != nil || !fi.IsDir() {
		return fmt.Errorf("loop: link directory %s: not a directory", s.cfg.Links)
	}
	if fi, err := os.Lstat(s.cfg.Socket); err == nil {
		if fi.Mode()&os.ModeSocket == 0 {
			return fmt.Errorf("loop: %s exists and is not a socket", s.cfg.Socket)
		}
		os.Remove(s.cfg.Socket)
	}
	ln, err := net.ListenUnix("unixpacket", &net.UnixAddr{Name: s.cfg.Socket, Net: "unixpacket"})
	if err != nil {
		return fmt.Errorf("loop: listen on %s: %w", s.cfg.Socket, err)
	}
	if err := os.Chmod(s.cfg.Socket, 0o600); err != nil {
		ln.Close()
		return fmt.Errorf("loop: chmod %s: %w", s.cfg.Socket, err)
	}
	s.ln = ln
	s.cfg.Log.Infof("loop: listening on %s, links in %s", s.cfg.Socket, s.cfg.Links)
	s.wg.Add(2)
	go func() {
		defer s.wg.Done()
		<-ctx.Done()
		s.closeAll()
	}()
	go func() {
		defer s.wg.Done()
		s.acceptLoop()
	}()
	return nil
}

// Wait blocks until the server has stopped: the listener, all channels and all links are gone.
func (s *Server) Wait() { s.wg.Wait() }

func (s *Server) closeAll() {
	s.ln.Close() // removes the socket file
	s.mu.Lock()
	for c := range s.conns {
		c.Close()
	}
	s.mu.Unlock()
}

func (s *Server) acceptLoop() {
	for {
		conn, err := s.ln.AcceptUnix()
		if err != nil {
			if !errors.Is(err, net.ErrClosed) {
				s.cfg.Log.Errorf("loop: accept: %v", err)
			}
			return
		}
		s.mu.Lock()
		s.conns[conn] = struct{}{}
		s.mu.Unlock()
		s.wg.Add(1)
		go func() {
			defer s.wg.Done()
			s.handle(conn)
			s.mu.Lock()
			delete(s.conns, conn)
			s.mu.Unlock()
		}()
	}
}

// ValidName says whether name is a legal slave name: 1 to 63 bytes of letters, digits, '_', '-'
// and '.', not starting with a dot. The name becomes a file name in the link directory.
func ValidName(name string) bool {
	if len(name) == 0 || len(name) > MaxName || name[0] == '.' {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_', c == '-', c == '.':
		default:
			return false
		}
	}
	return true
}

func reply(conn *net.UnixConn, errno syscall.Errno) error {
	var b [5]byte
	b[0] = TypeReply
	binary.NativeEndian.PutUint32(b[1:], uint32(errno))
	_, err := conn.Write(b[:])
	return err
}

// handle serves one connection from its 'C' message to its end.
func (s *Server) handle(conn *net.UnixConn) {
	log := s.cfg.Log
	defer conn.Close()
	var got bool
	var gotMu sync.Mutex
	tm := s.cfg.Clock.NewTimer(s.cfg.HandshakeTimeout)
	stopWatch := make(chan struct{})
	defer close(stopWatch)
	defer tm.Stop()
	go func() {
		select {
		case <-tm.C():
			gotMu.Lock()
			late := !got
			gotMu.Unlock()
			if late {
				log.Warnf("loop: connection sent no create message within %v, closed", s.cfg.HandshakeTimeout)
				conn.Close()
			}
		case <-stopWatch:
		}
	}()
	buf := make([]byte, MaxMessage+1)
	n, err := conn.Read(buf)
	gotMu.Lock()
	got = true
	gotMu.Unlock()
	if err != nil {
		log.Warnf("loop: connection ended before a create message: %v", err)
		return
	}
	if buf[0] != TypeCreate {
		log.Warnf("loop: first message must be 'C' with a name, got type 0x%02x, %d bytes; connection closed", buf[0], n)
		return
	}
	name := string(buf[1:n])
	if !ValidName(name) {
		log.Warnf("loop: create refused: bad slave name %q (1 to %d bytes of letters, digits, '_', '-', '.')", name, MaxName)
		reply(conn, syscall.EINVAL)
		return
	}
	c, errno := s.create(name, conn)
	if errno != 0 {
		reply(conn, errno)
		return
	}
	defer s.release(name)
	if err := reply(conn, 0); err != nil {
		log.Warnf("loop: %s: reply failed: %v", name, err)
		c.shutdown("reply failed")
		c.wait()
		return
	}
	c.run(buf)
}

// create reserves the name and builds the channel (PTY, watch, link).
func (s *Server) create(name string, conn *net.UnixConn) (*channel, syscall.Errno) {
	log := s.cfg.Log
	s.mu.Lock()
	if _, busy := s.active[name]; busy {
		s.mu.Unlock()
		log.Warnf("loop: create %s refused: the name is in use (EBUSY)", name)
		return nil, syscall.EBUSY
	}
	if len(s.active) >= s.cfg.MaxChannels {
		s.mu.Unlock()
		log.Warnf("loop: create %s refused: all %d channels are in use (EMFILE)", name, s.cfg.MaxChannels)
		return nil, syscall.EMFILE
	}
	c := &channel{s: s, name: name, conn: conn, kick: make(chan struct{}, 1), st: s.cfg.Stats.Channel(name),
		dropLog: logx.NewEvery(time.Second), done: make(chan struct{})}
	s.active[name] = c
	s.mu.Unlock()
	fail := func(errno syscall.Errno, format string, args ...any) (*channel, syscall.Errno) {
		log.Errorf("loop: create %s failed: %s", name, fmt.Sprintf(format, args...))
		s.release(name)
		return nil, errno
	}
	link := filepath.Join(s.cfg.Links, name)
	p, err := pty.Open(link)
	if err != nil {
		if errors.Is(err, pty.ErrNotLink) {
			return fail(syscall.EEXIST, "%v", err)
		}
		return fail(syscall.EIO, "%v", err)
	}
	w, err := newWatcher(p.SlaveName())
	if err != nil {
		p.Close()
		return fail(syscall.EIO, "%v", err)
	}
	c.p, c.w, c.link = p, w, link
	log.Infof("loop: %s: created, %s -> %s", name, link, p.SlaveName())
	return c, 0
}

func (s *Server) release(name string) {
	s.mu.Lock()
	delete(s.active, name)
	s.mu.Unlock()
}

// channel is one slave device: a connection, a PTY, and the state of its openers.
type channel struct {
	s       *Server
	name    string
	conn    *net.UnixConn
	p       *pty.PTY
	w       *watcher
	link    string
	st      *stats.LoopChan
	dropLog *logx.Every
	ibuf    [4096]byte // inotify read buffer, used under mu

	mu      sync.Mutex // opens, pending
	opens   int
	pending uint32 // event bits not yet sent
	kick    chan struct{}

	wmu sync.Mutex // serializes writes to the socket, so 'E' and 'D' keep their order; guards reported
	// reported is the open state that the last 'E' message told multimacd (false before the first).
	reported bool
	// held are the event bits of an open and close pair that was not sent (under wmu): the data path
	// sends them if bytes of that session follow.
	held uint32

	once sync.Once
	done chan struct{}
	wg   sync.WaitGroup
}

func (c *channel) wait() { c.wg.Wait() }

// shutdown ends the channel: it hangs up the slave (closing the PTY master gives clients EIO and
// POLLHUP, like eq3_char_loop v1.6 when the master closes), removes the link and closes the socket.
func (c *channel) shutdown(why string) {
	c.once.Do(func() {
		c.s.cfg.Log.Infof("loop: %s: closing: %s", c.name, why)
		close(c.done)
		c.conn.Close()
		c.p.Close()
		c.w.Close()
	})
}

// run starts the helper goroutines and reads the socket until it ends. buf is a scratch buffer
// of MaxMessage+1 bytes.
func (c *channel) run(buf []byte) {
	c.s.cfg.Pin() // this goroutine reads the socket; it ends with the channel and takes its thread along
	log := c.s.cfg.Log
	c.wg.Add(3)
	go func() { defer c.wg.Done(); c.sender() }()
	go func() { defer c.wg.Done(); c.watchLoop() }()
	go func() { defer c.wg.Done(); c.ptyReader() }()
	// The slave may have been opened between link creation and now; the queue holds it.
	c.kickSender()
	reason := "master closed the socket"
	for {
		n, err := c.conn.Read(buf)
		if err != nil {
			select {
			case <-c.done:
				reason = "stopped"
			default:
				if !errors.Is(err, io.EOF) {
					reason = "socket read: " + err.Error()
					c.st.Errors.Add(1)
				}
			}
			break
		}
		if n < 1 || n > MaxMessage || buf[0] != TypeData {
			c.st.Errors.Add(1)
			log.Warnf("loop: %s: invalid message from multimacd: type 0x%02x, %d bytes (only 'D' with at most %d bytes is valid here)", c.name, buf[0], n, MaxData)
			reason = "protocol error"
			break
		}
		c.toSlave(buf[1:n])
	}
	c.shutdown(reason)
	c.wait()
	log.Infof("loop: %s: gone", c.name)
}

// toSlave writes a 'D' payload to the PTY master. It never waits: what does not fit is dropped.
func (c *channel) toSlave(b []byte) {
	log := c.s.cfg.Log
	if len(b) == 0 {
		return
	}
	if log.Enabled(logx.Trace) {
		log.Tracef("loop: %s: mmd->slave %d bytes: %s", c.name, len(b), hexDump(b))
	}
	w, dropped, err := c.p.Write(b)
	if w > 0 {
		c.st.ToSlaveFrames.Add(1)
		c.st.ToSlaveBytes.Add(uint64(w))
	}
	if dropped > 0 {
		c.st.Drops.Add(1)
		c.st.DropBytes.Add(uint64(dropped))
		if ok, n := c.dropLog.Allow(c.s.cfg.Clock.Now()); ok {
			log.Warnf("loop: %s: slave buffer full, dropped %d bytes (%d more drops in the last second)", c.name, dropped, n)
		}
	}
	if err != nil && !errors.Is(err, os.ErrClosed) {
		c.st.Errors.Add(1)
		log.Errorf("loop: %s: write to slave: %v", c.name, err)
	}
}

// ptyReader forwards what the client writes to the slave as 'D' messages.
func (c *channel) ptyReader() {
	c.s.cfg.Pin()
	log := c.s.cfg.Log
	buf := make([]byte, MaxMessage)
	buf[0] = TypeData
	for {
		n, err := c.p.Read(buf[1:])
		if n > 0 {
			// An open that came before these bytes must reach multimacd before them.
			c.drain()
			c.wmu.Lock()
			err2 := c.sendEventsLocked(true)
			if err2 == nil {
				if log.Enabled(logx.Trace) {
					log.Tracef("loop: %s: slave->mmd %d bytes: %s", c.name, n, hexDump(buf[1:1+n]))
				}
				_, err2 = c.conn.Write(buf[:1+n])
				if err2 == nil {
					c.st.ToMMDFrames.Add(1)
					c.st.ToMMDBytes.Add(uint64(n))
				}
			}
			c.wmu.Unlock()
			if err2 != nil {
				c.fail("socket write", err2)
				return
			}
		}
		if err != nil {
			if !errors.Is(err, os.ErrClosed) {
				c.fail("pty read", err)
			}
			return
		}
	}
}

// fail ends the channel after an I/O error, unless it is ending anyway.
func (c *channel) fail(what string, err error) {
	select {
	case <-c.done:
		return
	default:
	}
	c.st.Errors.Add(1)
	c.shutdown(what + ": " + err.Error())
}

// watchLoop turns inotify events into opener counts, and sleeps in the poller while there are none.
func (c *channel) watchLoop() {
	c.s.cfg.Pin()
	for {
		got := false
		err := c.w.rc.Read(func(fd uintptr) bool {
			got = c.drainFD(int(fd))
			return got // true: look again at once; false: wait until the descriptor is readable
		})
		if err != nil {
			return
		}
	}
}

// drain applies the inotify events that are queued right now. The data path calls it before it
// forwards bytes, so that an open is always counted before the data a client writes after it.
func (c *channel) drain() {
	// Control, not Read: watchLoop holds the read lock of the file while it waits.
	c.w.rc.Control(func(fd uintptr) {
		c.drainFD(int(fd))
	})
}

// drainFD reads and applies queued events; it reports whether there were any.
func (c *channel) drainFD(fd int) bool {
	log := c.s.cfg.Log
	c.mu.Lock()
	defer c.mu.Unlock()
	evs := readEvents(fd, c.ibuf[:])
	for _, e := range evs {
		switch {
		case e.overflow:
			c.st.Errors.Add(1)
			log.Warnf("loop: %s: inotify queue overflow, the open state may be wrong until the next close", c.name)
		case e.open:
			c.opens++
			switch c.opens {
			case 1:
				// eq3loop_open_slave resets the master-to-slave buffer: bytes that multimacd wrote
				// while nobody had the slave open are stale.
				if err := c.p.FlushToSlave(); err != nil {
					log.Warnf("loop: %s: flush of stale bytes failed: %v", c.name, err)
				}
				c.st.Opens.Add(1)
				c.pending |= EvOpened
				log.Infof("loop: %s: slave opened", c.name)
			case 2:
				// eq3_char_loop answers a second open with EBUSY; a PTY cannot. Both clients
				// share one byte stream, the counter keeps the slave open until both are gone.
				log.Warnf("loop: %s: a second client opened the slave; both share the stream", c.name)
			}
		case e.closed:
			if c.opens == 0 {
				continue // closed a descriptor that was open before the watch started
			}
			c.opens--
			if c.opens == 0 {
				c.st.Closes.Add(1)
				c.pending |= EvClosed
				log.Infof("loop: %s: slave closed", c.name)
			}
		}
	}
	if len(evs) > 0 && c.pending != 0 {
		c.kickSender()
	}
	return len(evs) > 0
}

func (c *channel) kickSender() {
	select {
	case c.kick <- struct{}{}:
	default:
	}
}

// sender sends the pending event bits. Several transitions that happen before it runs make one
// message, like several events that stay unread until the next IOCGEVENTS.
func (c *channel) sender() {
	c.s.cfg.Pin()
	for {
		select {
		case <-c.kick:
		case <-c.done:
			return
		}
		c.wmu.Lock()
		err := c.sendEventsLocked(false)
		c.wmu.Unlock()
		if err != nil {
			c.fail("socket write", err)
			return
		}
	}
}

// sendEventsLocked sends the pending bits plus the current state as one 'E' message. The caller
// holds wmu. beforeData is set when bytes of the slave follow: then the open and close pair is sent
// even if multimacd never heard of the open (the order open, data, close stays visible).
func (c *channel) sendEventsLocked(beforeData bool) error {
	c.mu.Lock()
	ev := c.pending
	c.pending = 0
	if c.opens > 0 {
		ev |= StOpen
	}
	c.mu.Unlock()
	if beforeData {
		ev |= c.held
	}
	if ev&(EvOpened|EvClosed) == 0 {
		return nil
	}
	if !beforeData && !c.reported && ev&StOpen == 0 {
		// The slave was opened and closed again before multimacd heard of the open. A message would make
		// multimacd disconnect a client it never connected ("Subsystem N refusing upstream disconnect.
		// Client mismatch."), so the pair is dropped: for multimacd nothing happened. (HMIPServer does this
		// at its start.)
		c.s.cfg.Log.Debugf("loop: %s: open and close before multimacd was told, no events sent", c.name)
		c.held |= ev & (EvOpened | EvClosed)
		return nil
	}
	c.held = 0
	c.reported = ev&StOpen != 0
	var b [5]byte
	b[0] = TypeEvents
	binary.NativeEndian.PutUint32(b[1:], ev)
	c.s.cfg.Log.Debugf("loop: %s: events 0x%04x to multimacd", c.name, ev)
	_, err := c.conn.Write(b[:])
	return err
}

// hexDump formats at most 64 bytes of b for the trace level.
func hexDump(b []byte) string {
	more := ""
	if len(b) > 64 {
		b, more = b[:64], " ..."
	}
	return hex.EncodeToString(b) + more
}
