# Merge one staged subtree from several sensors into a single tar on stdout,
# streamed member by member, so nothing lands on this disk unencrypted.
#   python3 merge.py <malware|streams> name=ip [name=ip ...] | 7z a -si...
import subprocess, sys, tarfile
part, sensors = sys.argv[1], [a.split("=", 1) for a in sys.argv[2:]]
out = tarfile.open(fileobj=sys.stdout.buffer, mode="w|")
for name, ip in sensors:
    cmd = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=30", "-o", "ServerAliveInterval=10", "-p", "64295",
           f"honey@{ip}", f"cd ~/sample-staging && if [ -d {name}/{part} ]; then tar cf - {name}/{part}; fi"]
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    n = 0
    try:
        tin = tarfile.open(fileobj=p.stdout, mode="r|")
        for m in tin:
            out.addfile(m, tin.extractfile(m) if m.isfile() else None)
            n += m.isfile()
    except tarfile.ReadError:
        pass  # nothing staged for this part on this sensor
    rc = p.wait()
    print(f"  {name}/{part}: {n} files streamed (ssh exit {rc})", file=sys.stderr)
out.close()
