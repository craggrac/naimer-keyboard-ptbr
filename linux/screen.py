# The text on screen around the field you type in, read through AT-SPI (the Linux accessibility bus), for the decoder:
# the field's text before and after the cursor and the text shown above the field (the message you answer, the
# conversation). Run with the system Python, which has PyGObject: naimer_linux.py starts it and asks it one line at a
# time ("read" on stdin, one JSON line back on stdout). It keeps nothing: every reading is in memory until replaced.
# Never in password fields, password managers or prompts for a password (the lists below).
import json
import os
import sys
import time

import gi
gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib  # noqa: E402

LIMIT = 1500          # characters of each text, as the macOS app
BUDGET = 0.25         # seconds a reading may take
OBJ = '\ufffc'        # where a child (a link, an image) stands in its parent's text
NEVER = ('keepassxc', 'bitwarden', '1password', 'proton pass', 'proton-pass', 'gcr-prompter', 'pinentry', 'polkit',
         'hyprlock', 'seahorse', 'kwalletmanager', 'enpass', 'nordpass', 'lastpass', 'dashlane', 'ente auth')
R = Atspi.Role
SKIP = {R.PUSH_BUTTON, R.TOGGLE_BUTTON, R.MENU, R.MENU_BAR, R.MENU_ITEM, R.CHECK_MENU_ITEM, R.RADIO_MENU_ITEM,
        R.TOOL_BAR, R.PAGE_TAB_LIST, R.SCROLL_BAR, R.CHECK_BOX, R.RADIO_BUTTON, R.SLIDER, R.SPIN_BUTTON,
        R.COMBO_BOX, R.PASSWORD_TEXT, R.IMAGE, R.ICON, R.STATUS_BAR, R.TOOL_TIP, R.PROGRESS_BAR, R.SEPARATOR,
        R.POPUP_MENU, R.TEAROFF_MENU_ITEM, R.LIST_BOX, R.TREE, R.TREE_TABLE, R.LANDMARK, R.NOTIFICATION}
TEXT_ROLES = {R.LABEL, R.STATIC, R.TEXT, R.PARAGRAPH, R.HEADING, R.LINK, R.LIST_ITEM, R.TABLE_CELL, R.SECTION,
              R.BLOCK_QUOTE, R.CAPTION, R.ARTICLE, R.COMMENT}


class Over(Exception):
    pass


class Reader:
    def __init__(self):
        self.focused = None
        self.deadline = 0.0
        Atspi.EventListener.new(self.focus).register('object:state-changed:focused')

    def focus(self, ev):
        if ev.detail1:
            self.focused = ev.source

    def tick(self):
        if time.monotonic() > self.deadline:
            raise Over

    # ---- the field
    def active_app(self, pid=None):
        """the application of the window in front (by its process, when the compositor told it) and its window"""
        d = Atspi.get_desktop(0)
        for i in range(d.get_child_count()):
            a = d.get_child_at_index(i)
            if a is None or (pid and a.get_process_id() != pid):
                continue
            wins = [w for w in (a.get_child_at_index(j) for j in range(min(a.get_child_count(), 20))) if w is not None]
            for w in wins:
                if w.get_state_set().contains(Atspi.StateType.ACTIVE):
                    return a, w
            if pid and wins:
                return a, wins[0]
        return None, None

    def find_focused(self, n, depth=0):
        self.tick()
        if depth > 60:
            return None
        st = n.get_state_set()
        if st.contains(Atspi.StateType.FOCUSED) and st.contains(Atspi.StateType.EDITABLE):
            return n
        if not st.contains(Atspi.StateType.SHOWING) and depth > 1:
            return None
        for i in range(min(n.get_child_count(), 400)):
            c = n.get_child_at_index(i)
            if c is not None:
                got = self.find_focused(c, depth + 1)
                if got is not None:
                    return got
        return None

    @staticmethod
    def app_of(n):
        try:
            return n.get_application()
        except GLib.Error:
            return None

    @staticmethod
    def text(n, a=0, b=-1):
        try:
            if n.get_text_iface() is None:
                return None
            k = Atspi.Text.get_character_count(n)
            return Atspi.Text.get_text(n, max(0, a), k if b < 0 else min(b, k))
        except GLib.Error:
            return None

    # ---- the text above the field: backwards from it, through the siblings before it and theirs
    @staticmethod
    def embedded(n, t, kids):
        """the objects standing at each OBJ of n's text, in order: from its links when it has them, else its children"""
        try:
            if n.get_hypertext_iface() is not None:
                at = {}
                for i in range(Atspi.Hypertext.get_n_links(n)):
                    link = Atspi.Hypertext.get_link(n, i)
                    if link is not None:
                        at[Atspi.Hyperlink.get_start_index(link)] = Atspi.Hyperlink.get_object(link, 0)
                return [at.get(k) for k, c in enumerate(t) if c == OBJ]
        except GLib.Error:
            pass
        return [k for k in kids if k is not None]

    def forward_text(self, n, out, depth=0, inline=False):
        """n's text in reading order into out (a list of pieces); a child stands where its parent's text has OBJ"""
        self.tick()
        if depth > 40:
            return
        role = n.get_role()
        if role in SKIP:
            return
        st = n.get_state_set()
        if not st.contains(Atspi.StateType.SHOWING) or st.contains(Atspi.StateType.EDITABLE):
            return
        t = self.text(n) if role in TEXT_ROLES or n.get_child_count() == 0 else None
        kids = [n.get_child_at_index(i) for i in range(min(n.get_child_count(), 300))]
        if t is not None and t.strip(OBJ + ' \n'):
            parts = t.split(OBJ)
            embedded = self.embedded(n, t, kids) if len(parts) > 1 else []
            for i, p in enumerate(parts):
                out.append(p)
                if i < len(parts) - 1 and i < len(embedded) and embedded[i] is not None:
                    self.forward_text(embedded[i], out, depth + 1, inline=True)
            if not inline:
                out.append('\n')
            return
        if t is None and role == R.LABEL and n.get_name():
            out.append(n.get_name() + '\n')
            return
        for k in kids:
            if k is not None:
                self.forward_text(k, out, depth + 1)

    def above(self, field, top):
        got, total, node = [], 0, field
        try:
            while node is not None and total < LIMIT:
                parent = node.get_parent()
                if parent is None or parent.get_role() in (R.APPLICATION, R.DESKTOP_FRAME):
                    break
                i = node.get_index_in_parent()
                for j in range(i - 1, -1, -1):
                    sib = parent.get_child_at_index(j)
                    if sib is None:
                        continue
                    out = []
                    self.forward_text(sib, out)
                    t = ''.join(out)
                    if t.strip():
                        got.append(t)
                        total += len(t)
                        if total >= LIMIT:
                            break
                if parent == top:
                    break
                node = parent
        except Over:
            pass
        text = '\n'.join(x.strip('\n') for x in reversed(got))
        lines = [' '.join(x.split()) for x in text.split('\n')]
        return '\n'.join(x for x in lines if x)[-LIMIT:]

    def read(self, pid=None):
        self.deadline = time.monotonic() + BUDGET
        try:
            app, win = self.active_app(pid)
            if app is None:
                return dict(ok=False, why='no active window on the accessibility bus')
            name = app.get_name() or ''
            if any(x in name.lower() for x in NEVER):
                return dict(ok=False, why='never read', app=name)
            f = self.focused
            if f is None or self.app_of(f) != app or not f.get_state_set().contains(Atspi.StateType.FOCUSED):
                f = self.find_focused(win)
            if f is None:
                return dict(ok=False, why='no field in focus', app=name, pid=app.get_process_id())
            if f.get_role() == R.PASSWORD_TEXT:
                return dict(ok=False, why='password field', app=name)
            caret = Atspi.Text.get_caret_offset(f) if f.get_text_iface() is not None else -1
            before = self.text(f, caret - LIMIT, caret) if caret >= 0 else None
            after = self.text(f, caret, caret + LIMIT) if caret >= 0 else None
            above = self.above(f, win)
            return dict(ok=True, app=name, pid=app.get_process_id(), before=None if before is None else before.replace(OBJ, ''),
                        after=(after or '').replace(OBJ, ''), above=above,
                        ms=int((time.monotonic() - self.deadline + BUDGET) * 1000))
        except Over:
            return dict(ok=False, why='too slow')
        except GLib.Error as e:
            return dict(ok=False, why=str(e)[:200])


def main():
    r = Reader()
    loop = GLib.MainLoop()

    def line(fd, cond):
        ln = sys.stdin.readline()
        if not ln:
            loop.quit()
            return False
        op, _, pid = ln.strip().partition(' ')
        if op == 'read':
            sys.stdout.write(json.dumps(r.read(int(pid) if pid.isdigit() else None), ensure_ascii=False) + '\n')
            sys.stdout.flush()
        return True

    GLib.io_add_watch(sys.stdin.fileno(), GLib.IO_IN | GLib.IO_HUP, line)
    print(json.dumps(dict(ok=True, ready=True)), flush=True)
    loop.run()


def probe():
    """{pid: {name, nodes}}: how many objects each application shows (up to 50); without the accessibility switch a
    Chromium or Electron app shows its window and nothing in it"""
    out = {}
    d = Atspi.get_desktop(0)

    def count(n, left):
        k = 1
        for i in range(min(n.get_child_count(), 50)):
            if k >= left:
                break
            c = n.get_child_at_index(i)
            if c is not None:
                k += count(c, left - k)
        return k
    for i in range(d.get_child_count()):
        a = d.get_child_at_index(i)
        if a is None:
            continue
        try:
            out[a.get_process_id()] = dict(name=a.get_name(), nodes=count(a, 50))
        except GLib.Error:
            pass
    print(json.dumps(out))


if __name__ == '__main__':
    os.environ.setdefault('NO_AT_BRIDGE', '1')
    probe() if sys.argv[1:] == ['--probe'] else main()
