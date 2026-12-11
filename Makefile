.PHONY: app run stop test

app:
	scripts/bundle.sh

run: app stop
	open build/Thataway.app

stop:
	-pkill -x Thataway

test:
	swift test
