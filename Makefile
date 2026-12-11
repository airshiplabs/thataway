.PHONY: app run stop test

app:
	scripts/bundle.sh

run: app stop
	open build/Thataway.app

stop:
	-pkill -x Thataway
	while pgrep -x Thataway >/dev/null; do sleep 0.1; done

test:
	swift test
