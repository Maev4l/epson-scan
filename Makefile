ESCAN := packages/escan
MAC := packages/escan-mac

.PHONY: build test lint install clean

build:
	cd $(ESCAN) && go build -o bin/escan .
	swift build --package-path $(MAC)

test:
	cd $(ESCAN) && go test ./...
	swift test --package-path $(MAC)

lint:
	cd $(ESCAN) && golangci-lint run ./...
	swift format lint --strict --recursive $(MAC)/Sources $(MAC)/Tests

# Installs escan into $(go env GOPATH)/bin so it is on the PATH.
install:
	cd $(ESCAN) && go install .

clean:
	rm -rf $(ESCAN)/bin
