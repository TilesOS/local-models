"""Import this before loading a model outside worker.py. It takes the app's own lock, so two models never share the Mac."""
import fcntl,sys
from pathlib import Path
_held=(Path.home()/"Documents/Agents/Local Models/.worker.lock").open("a")
try:fcntl.flock(_held,fcntl.LOCK_EX|fcntl.LOCK_NB)
except BlockingIOError:sys.exit("Another model is running. Wait for it to finish, then try again.")
