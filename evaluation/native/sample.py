# gdb Python sampling profiler: run the inferior, send SIGINT to gdb at ~120 ms intervals,
# record `thread apply all bt` at each stop, continue. Writes the stops to $SAMPLE_OUT.
import gdb, os, signal, threading, time

out_path = os.environ.get("SAMPLE_OUT", "/out/samples.txt")
interval = float(os.environ.get("SAMPLE_INTERVAL", "0.12"))
done = False

def ticker():
    while not done:
        time.sleep(interval)
        try:
            os.kill(os.getpid(), signal.SIGINT)
        except Exception:
            return

gdb.execute("set pagination off")
gdb.execute("set confirm off")
gdb.execute("set print thread-events off")
threading.Thread(target=ticker, daemon=True).start()

stops = []
try:
    gdb.execute("run")
except BaseException as e:
    pass

while True:
    inf = gdb.selected_inferior()
    try:
        alive = inf.pid != 0 and len(inf.threads()) > 0
    except Exception:
        alive = False
    if not alive:
        break
    try:
        bt = gdb.execute("thread apply all bt 14", to_string=True)
    except Exception as e:
        bt = "ERR %s" % e
    stops.append(bt)
    try:
        gdb.execute("continue")
    except BaseException:
        pass
    # after continue returns (interrupt or exit), loop checks aliveness

done = True
with open(out_path, "w") as f:
    for s in stops:
        f.write("\n===SAMPLE===\n")
        f.write(s)
print("SAMPLER samples=%d" % len(stops))
