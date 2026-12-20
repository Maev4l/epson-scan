ESCAN := packages/escan

.PHONY: build test lint install clean

build:
	cd $(ESCAN) && go build -o bin/escan .

test:
	cd $(ESCAN) && go test ./...

lint:
	cd $(ESCAN) && golangci-lint run ./...

# Installs escan into $(go env GOPATH)/bin so it is on the PATH.
install:
	cd $(ESCAN) && go install .

clean:
	rm -rf $(ESCAN)/bin
