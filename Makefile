.DEFAULT_GOAL := build
.PHONY: build test app ios clean
build:
	swift build
test:
	swift test
app:
	bash Scripts/build-app.sh $(CONFIG)
ios:
	xcodebuild -project ios/CodaIOS.xcodeproj -scheme CodaIOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
clean:
	swift package clean
