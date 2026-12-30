"""Render Apprise API's sender configurations from the decrypted secrets.

Runs once per deployment in apprise-config, with the Apprise image as
svc-app-apprise (3152) and no network. For each sender whose password is set
it writes, through Apprise API's own storage class:

  /config/<sender>.cfg         alerts=slack://<bot token>/+<channel id>
  /config/.<sender>.lock       locked access, username <sender>, Django hash

Every sender posts to the one Slack channel set here, the only destination:
stateless notifications are disabled and only the slack service is allowed,
so a sender can't add a target. Files are replaced atomically, so the running
apprise keeps serving during a redeploy, and a sender whose password is
removed loses its key on the next deployment.
"""

import os
import re
import sys

SENDERS = {
    "gatus": "APPRISE_GATUS_PASSWORD",
    "alertmanager": "APPRISE_ALERTMANAGER_PASSWORD",
    "home-assistant": "APPRISE_HOME_ASSISTANT_PASSWORD",
}
TAG = "alerts"
# A bot token (xoxb), never a user token, so the app's scopes bound it.
TOKEN_RE = re.compile(r"^xoxb-[0-9A-Za-z-]{20,250}$")
# A public (C) or private (G) channel ID, not a name: names can be renamed.
CHANNEL_ID_RE = re.compile(r"^[CG][A-Z0-9]{8,12}$")
PASSWORD_RE = re.compile(r"^[A-Za-z0-9]{32,128}$")
PLACEHOLDERS = {"GENERATE", "CHANGE_ME"}


def fail(message):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


def main():
    token = os.environ.get("SLACK_BOT_TOKEN", "")
    if not TOKEN_RE.fullmatch(token):
        fail("SLACK_BOT_TOKEN is missing or is not a Slack bot token (xoxb-...)")

    channel = os.environ.get("SLACK_CHANNEL_ID", "")
    if not CHANNEL_ID_RE.fullmatch(channel):
        fail("SLACK_CHANNEL_ID must be a Slack channel ID such as C0123456789")

    logins = {}
    for sender in SENDERS:
        value = os.environ.get(SENDERS[sender], "")
        if value == "":
            continue
        if value in PLACEHOLDERS or not PASSWORD_RE.fullmatch(value):
            fail(f"{SENDERS[sender]} must be empty or 32 to 128 letters and digits")
        logins[sender] = value

    if len(set(logins.values())) != len(logins):
        fail("every sender needs its own password")
    enabled = [sender for sender in SENDERS if sender in logins]

    # Apprise API's settings read these at import time.
    os.environ["APPRISE_CONFIG_DIR"] = "/config"
    os.environ["APPRISE_STATEFUL_MODE"] = "simple"
    os.environ.setdefault("DJANGO_SETTINGS_MODULE", "core.settings")
    sys.path.insert(0, "/opt/apprise/webapp")

    import django

    django.setup()

    from api.auth import Authentication
    from api.utils import ConfigCache

    # Apprise API writes each file to a temporary name and renames it into
    # place, so a running apprise always reads a complete key and login while
    # this re-renders them on a redeploy.
    # "+" marks a channel ID for Apprise's Slack plugin.
    url = "{}=slack://{}/+{}".format(TAG, token, channel)
    for sender in enabled:
        if not ConfigCache.put(sender, url + "\n", "text"):
            fail(f"could not write the {sender} configuration")
        if not ConfigCache.set_auth(sender, sender, logins[sender], access=Authentication.ACCESS_LOCK):
            fail(f"could not write the {sender} login")

    # A sender whose password was removed loses its login first, then its key.
    for sender in SENDERS:
        if sender in logins:
            continue
        for name in (f".{sender}.lock", f"{sender}.cfg", f"{sender}.yml", f".{sender}.created"):
            path = os.path.join("/config", name)
            if os.path.lexists(path):
                os.remove(path)

    # Report only names from the constants above, never a secret.
    if enabled:
        print(f"apprise-config: rendered keys {', '.join(enabled)} (one Slack channel, tag {TAG})")
    else:
        print("apprise-config: no sender password is set; Apprise starts without keys")


if __name__ == "__main__":
    main()
