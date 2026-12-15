.PHONY: app run stop test e2e verify verify-app verify-site verify-scripts verify-up verify-down

app:
	scripts/bundle.sh

run: app stop
	until open build/Wield.app 2>/dev/null; do sleep 0.2; done

stop:
	-pkill -x Wield
	while pgrep -x Wield >/dev/null; do sleep 0.1; done

test:
	swift test

e2e:
	scripts/e2e.sh

verify: test verify-scripts verify-site verify-app

verify-app:
	scripts/verify/build.sh
	scripts/verify/app.py

verify-site:
	scripts/verify/site.py

verify-scripts:
	scripts/verify/scripts.py

verify-up:
	scripts/verify/build.sh
	scripts/verify/session.py up

verify-down:
	scripts/verify/session.py down
