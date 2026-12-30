#!/command/with-contenv sh
# shellcheck shell=sh
# lighttpd in the foreground as the container uid, with the container's own configuration.
exec nice -n 5 /usr/sbin/lighttpd -D -f /etc/lighttpd-container/main.conf
