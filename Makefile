.PHONY: app run stop test

app:
	scripts/bundle.sh

run: app stop
	until open build/Thataway.app 2>/dev/null; do sleep 0.2; done

stop:
	-pkill -x Thataway
	while pgrep -x Thataway >/dev/null; do sleep 0.1; done

test:
	swift test
