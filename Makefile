.PHONY: app run stop test e2e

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
