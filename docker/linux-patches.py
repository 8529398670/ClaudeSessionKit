"""Small patches that let Session Kit 0.4.x run on Linux in this container.

Each patch replaces one exact piece of text and fails the build loudly if that
text is not found, so a kit upgrade that changes the code is noticed at build
time instead of silently doing nothing.

1. sessionmail/_detect.py: the pager waits for new mail with kqueue, which
   Linux lacks, so on Linux it refused to listen at all. The wait already
   polls every second behind the kqueue event; without kqueue it now just
   polls.
2. sessiontools/start/default_seat.py: the default seat (`session start`,
   the one Delta messages and calls reach) was macOS-only, "until sessionmail
   can read Linux start times". sessionmail reads /proc/<pid>/stat on Linux,
   so the seat is allowed on Linux too.
3. sessionphone/service.py: the phone bot's install refused without macOS's
   launchd. The container ships a launchctl stand-in, so the bot installs
   whenever `launchctl` is on PATH.
4. sessionmail/postfix/vmailbox-gen: the alias map gives the seat's mail a
   "doorbell" copy in the live session's box, which is what wakes the session.
   A session counts as live when its start time matches the procStart Claude
   Code recorded. On Linux that is clock ticks since boot, not a date, so no
   session was ever live and phone messages never woke the seat. The ticks are
   now turned into a time (boot time + ticks / CLK_TCK).
"""
import sys
from pathlib import Path

SITE = Path(sys.argv[1])

PATCHES = [
    (
        "sessionmail/_detect.py",
        '    return hasattr(select, "kqueue")\n',
        '    return True  # linux-patches: polling stands in for kqueue on Linux\n',
    ),
    (
        "sessionmail/_detect.py",
        "    if not can_watch():\n        raise Unsupported()\n    new = _new_dir(Path(box))\n",
        "    if not can_watch():\n        raise Unsupported()\n    new = _new_dir(Path(box))\n"
        "    if not hasattr(select, \"kqueue\"):  # linux-patches: poll-only wait\n"
        "        return _detect_poll(new, poll=poll, timeout=timeout, settle=settle,\n"
        "                            parent=parent, ignore=ignore, older_than=older_than)\n",
    ),
    (
        "sessionmail/_detect.py",
        "def follow(box: Path | str, on_wake",
        '''def _detect_poll(new, *, poll, timeout, settle, parent, ignore, older_than):
    """linux-patches: detect()'s loop with a sleep where kqueue would wait."""
    deadline = None if timeout is None else time.monotonic() + timeout
    while True:
        present = _listing(new, ignore)
        wait = poll
        if present:
            due = True
            if older_than is not None:
                threshold = older_than() if callable(older_than) else older_than
                age = _oldest_age(new, present)
                due = age is not None and age >= threshold
                if not due and age is not None:
                    wait = min(poll, threshold - age)
            if due:
                if settle > 0:
                    time.sleep(settle)
                    present = _listing(new, ignore)
                return [Arrival(n, _message_id(new / n), new / n) for n in present]
        if parent is not None and os.getppid() != parent:
            raise CallerGone(f"caller {parent} went; not waiting alone")
        now = time.monotonic()
        if deadline is not None and now >= deadline:
            what = "held nothing old enough" if older_than is not None else "stayed empty"
            raise Timeout(f"new/ under {new.parent} {what} for {timeout:g}s")
        if deadline is not None:
            wait = min(wait, deadline - now)
        time.sleep(max(0.0, wait))


def follow(box: Path | str, on_wake''',
    ),
    (
        "sessiontools/start/default_seat.py",
        'HEARING_PLATFORM = "darwin"\n',
        'HEARING_PLATFORM = sys.platform  # linux-patches: the seat hears on Linux too\n',
    ),
    (
        "sessionmail/postfix/vmailbox-gen",
        """  printf '%s\\n' "$cars" | jq -s -c --arg ps "$ps_tab" '
    def epoch: try (gsub(" +"; " ") | sub("^ | $"; ""; "g")
                    | strptime("%a %b %d %H:%M:%S %Y") | mktime) catch null;""",
        """  # linux-patches: on Linux, Claude Code's sidecar procStart is clock ticks since
  # boot (/proc/<pid>/stat field 22), not ps's lstart date: turn it into epoch seconds.
  local btime hz
  btime="$(awk '/^btime /{print $2}' /proc/stat 2>/dev/null)"
  hz="$(getconf CLK_TCK 2>/dev/null)"
  printf '%s\\n' "$cars" | jq -s -c --arg ps "$ps_tab" \\
      --argjson btime "${btime:-0}" --argjson hz "${hz:-100}" '
    def epoch: if test("^[0-9]+$") then ($btime + (tonumber / $hz))
               else try (gsub(" +"; " ") | sub("^ | $"; ""; "g")
                    | strptime("%a %b %d %H:%M:%S %Y") | mktime) catch null end;""",
    ),
    (
        "sessionphone/service.py",
        '    return sys.platform == "darwin" and shutil.which("launchctl") is not None\n',
        '    return shutil.which("launchctl") is not None  # linux-patches: the launchctl shim\n',
    ),
]


def main() -> int:
    for rel, old, new in PATCHES:
        f = SITE / rel
        text = f.read_text()
        if new in text:
            print(f"already patched: {rel}")
            continue
        n = text.count(old)
        if n != 1:
            print(f"linux-patches: expected 1 match in {rel}, found {n}:\n{old}", file=sys.stderr)
            return 1
        f.write_text(text.replace(old, new))
        print(f"patched: {rel}")
    # the default seat module must import sys for patch 2
    seat = (SITE / "sessiontools/start/default_seat.py").read_text()
    if "\nimport sys\n" not in seat:
        print("linux-patches: default_seat.py does not import sys", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
