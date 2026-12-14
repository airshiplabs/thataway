#!/usr/bin/env python3
"""Usage: session.py up [--empty-profile] | down | status

up      Start the stub model, the fixture window, and the hooked Wield with a
        fresh profile, and leave them running for scripts/verify/wieldctl.
        --empty-profile starts Wield with no connections, as on first launch.
down    Stop the three processes that up started and delete the profile.
status  Print the running session.

Build first with scripts/verify/build.sh. The hooked Wield uses its own
shortcuts and profile, so a Wield you already have running is left alone."""

import json
import sys

import harness


def main(arguments):
    if arguments == ["up"] or arguments == ["up", "--empty-profile"]:
        session = harness.up(empty_profile="--empty-profile" in arguments)
        print(json.dumps(session, indent=2))
    elif arguments == ["down"]:
        harness.down()
    elif arguments == ["status"]:
        print(json.dumps(harness.load_session(), indent=2))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except harness.Failure as failure:
        sys.exit("error: %s" % failure)
