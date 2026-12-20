ESCAN := packages/escan
MAC := packages/escan-mac
APP := $(MAC)/build/Escan.app
# "-" signs ad hoc, enough to run on this Mac; set a real identity to keep
# local-network permission across rebuilds.
SIGN_IDENTITY ?= -

.PHONY: build test lint app install clean

build:
	cd $(ESCAN) && go build -o bin/escan .
	swift build --package-path $(MAC)

test:
	cd $(ESCAN) && go test ./...
	swift test --package-path $(MAC)

lint:
	cd $(ESCAN) && golangci-lint run ./...
	swift format lint --strict --recursive $(MAC)/Sources $(MAC)/Tests

# SwiftPM builds a bare executable; the bundle is assembled by hand so no Xcode project is needed.
app:
	swift build -c release --package-path $(MAC)
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp $$(swift build -c release --package-path $(MAC) --show-bin-path)/Escan $(APP)/Contents/MacOS/Escan
	cp $(MAC)/Resources/Info.plist $(APP)/Contents/Info.plist
	codesign --force --sign "$(SIGN_IDENTITY)" $(APP)

# Installs escan into $(go env GOPATH)/bin so it is on the PATH, and Escan.app into /Applications.
install: app
	cd $(ESCAN) && go install .
	rm -rf /Applications/Escan.app
	cp -R $(APP) /Applications/Escan.app

clean:
	rm -rf $(ESCAN)/bin $(MAC)/build $(MAC)/.build
