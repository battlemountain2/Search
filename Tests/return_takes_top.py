#!/usr/bin/env python3
"""Settings › Browsing › Return takes the top suggestion (#1556): with it on,
the primary search row is picked as you type. Local results stay below web
results. Off, nothing is picked and Return searches the typed words. The field
keeps what was typed, Up clears an automatic pick, Down walks visual order,
and an address typed out goes where it says.

Build first (`./build.sh` or `./build.sh debug`), then
`python3 Tests/return_takes_top.py`. It uses the split suite's harness:
started hidden in a world of its own, keys pressed through the app's own
event queue, pages from a server on this Mac.
"""
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import split_view as sv  # noqa: E402

sv.use("return-takes-top")
WORDS = "kettlebell"
PAGE = "notes/kettlebell-club"


def cmd_t():
    sv.cmd({"do": "press", "code": 17, "chars": "t", "mods": ["cmd"], "letgo": True})
    time.sleep(0.8)


def type_in(text):
    sv.cmd({"do": "field", "text": text, "type": True})
    time.sleep(0.6)
    return sv.cmd({"do": "suggest"})


def go():
    s = sv.cmd({"do": "suggest", "action": "go"})
    time.sleep(1.0)
    return s


def world(on):
    """Been to the page once, in a tab of its own (bench tabs leave no
    history), then a new tab to type in."""
    sv.setup(**{"field.top": on, "search.wikipedia": False})
    sv.launch()
    sv.cmd({"do": "ui", "show": f"{sv.BASE}/{PAGE}"})
    time.sleep(1.5)
    cmd_t()


def main():
    t = sv.T()
    try:
        world(False)
        s = type_in(WORDS)
        ordered = [s["offers"][i] for i in s["displayOrder"]]
        t.ok("web search appears above the matching local page",
             ordered[0][1] == "search" and ordered[-1][1] in ("open", "visited")
             and ordered[-1][2].endswith(PAGE), ordered)
        t.ok("and nothing is picked", s["picked"] == -1, s["picked"])
        up = sv.cmd({"do": "suggest", "action": "walk", "step": -1})
        t.ok("Up starts on a local result", up["offers"][up["picked"]][1] in ("open", "visited"), up["offers"])
        type_in(WORDS)
        down = sv.cmd({"do": "suggest", "action": "walk", "step": 1})
        t.ok("Down starts on a search result", down["offers"][down["picked"]][1] in ("search", "suggested"), down["offers"])
        sv.cmd({"do": "suggest", "action": "esc"})
        cmd_t()
        type_in(WORDS)
        s = go()
        t.ok("Return searches the words", not s["address"].endswith(PAGE), s["address"])

        url = f"{sv.BASE}/{PAGE}"
        cmd_t()
        s = type_in(url)
        t.ok("a typed URL offers its open tab without selecting the row",
             s["picked"] == -1 and any(kind == "open" and u == url for _, kind, u in s["offers"]), s["offers"])
        sv.cmd({"do": "suggest", "action": "walk", "step": -1})
        go()
        tabs = sv.cmd({"do": "tabs"})["tabs"]
        t.ok("choosing the open tab leaves one copy", sum(tab.get("url") == url for tab in tabs) == 1, tabs)
        cmd_t()
        type_in(url)
        go()
        tabs = sv.cmd({"do": "tabs"})["tabs"]
        t.ok("Return on the typed URL can open another copy", sum(tab.get("url") == url for tab in tabs) == 2, tabs)
        cmd_t()
        type_in(url)
        for tab in tabs:
            if tab.get("url") == url:
                sv.sp("close", id=tab["id"])
        time.sleep(0.4)
        s = sv.cmd({"do": "suggest"})
        t.ok("closing matching tabs refreshes results without retyping",
             s["typed"] == url and not any(kind == "open" and u == url for _, kind, u in s["offers"]), s)
        sv.quit()

        world(True)
        s = type_in(WORDS)
        t.ok("on: the search row is picked as you type",
             s["picked"] >= 0 and s["offers"][s["picked"]][1] == "search", (s["picked"], s["offers"]))
        t.ok("and the field keeps what was typed", s["completed"] == WORDS, s["completed"])
        s = go()
        t.ok("Return goes to the search engine", not s["address"].endswith(PAGE), s["address"])

        cmd_t()
        type_in(WORDS)
        s = sv.cmd({"do": "suggest", "action": "walk", "step": -1})
        t.ok("↑ lets go of the row", s["picked"] == -1 and s["completed"] == WORDS, (s["picked"], s["completed"]))
        s = go()
        t.ok("then Return searches the words", not s["address"].endswith(PAGE), s["address"])

        cmd_t()
        before = type_in(WORDS)
        order = before["displayOrder"]
        s = sv.cmd({"do": "suggest", "action": "walk", "step": 1})
        t.ok("Down walks the visual list", s["picked"] == order[order.index(before["picked"]) + 1], s["picked"])
        sv.cmd({"do": "suggest", "action": "esc"})
        time.sleep(0.4)

        cmd_t()
        s = type_in("example.com/kettlebell")
        t.ok("an address typed out is not swapped for a row", s["picked"] == -1, s["picked"])
    finally:
        sv.finish()
    t.done()
    sys.exit(1 if t.failed else 0)


main()
