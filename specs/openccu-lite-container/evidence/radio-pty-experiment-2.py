import os, time, importlib.util, sys
spec = importlib.util.spec_from_file_location("e", "radio-pty-experiment-1.py")
src = open("radio-pty-experiment-1.py").read().split("print(\"python\"")[0]
exec(src)
data = bytes(range(256))
def trial(label, make_raw):
    m, s = newpty(); h = os.open(s, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    if make_raw: raw(h)
    os.write(m, data); time.sleep(0.1)
    try: a = os.read(h, 4096)
    except OSError: a = b""
    os.write(h, data); time.sleep(0.1)
    try: b = os.read(m, 4096)
    except OSError: b = b""
    print(label, "master->slave identical:", a == data, len(a), "| slave->master identical:", b == data, len(b))
trial("cooked (default)", False)
trial("raw           ", True)
