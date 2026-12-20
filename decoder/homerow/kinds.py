# The kind of writing a line is (search, mail, chat, terminal), from the field and the app in front.
import os
APPS = {**dict.fromkeys(('com.apple.Terminal', 'com.googlecode.iterm2', 'com.mitchellh.ghostty', 'dev.warp.Warp-Stable', 'net.kovidgoyal.kitty', 'org.alacritty', 'org.tabby'), 'prompt'), **dict.fromkeys(('com.apple.mail', 'org.mozilla.thunderbird', 'com.microsoft.Outlook'), 'email'), **dict.fromkeys(('com.apple.MobileSMS', 'net.whatsapp.WhatsApp', 'com.tinyspeck.slackmacgap', 'com.hnc.Discord', 'ru.keepcoder.Telegram', 'org.whispersystems.signal-desktop'), 'chat')}
for _pair in os.environ.get('HOMEROW_CONTEXT_APPS', '').split(','):
    _app, _, _kind = _pair.strip().partition('=')
    if _app:
        APPS[_app] = _kind or None

def source_of(context_kind=None, context_app=None):
    if context_kind == 'plain':
        return None
    # an app set up in naimer-keyboard config has a place of its own, except in its address bar and its searches
    if isinstance(context_app, str) and context_kind not in ('launcher', 'search', 'address'):
        from homerow import profiles
        if context_app in profiles.apps():
            return profiles.PREFIX + context_app
    if context_kind in ('launcher', 'prompt', 'email', 'chat'):
        return context_kind
    if context_kind in ('search', 'address'):
        return 'search'
    return APPS.get(context_app) if isinstance(context_app, str) else None
