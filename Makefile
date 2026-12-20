TOOLS = docker compose -p shopping-tools -f compose.tools.yaml
.PHONY: deps fmt fmt-check lint vet vuln test service-test e2e build up down logs check dependency-check infra-test cache-dirs
.PHONY: check-local docker-deps docker-fmt docker-check
deps:
	go mod download
	npm --prefix web ci --prefer-offline --no-audit --no-fund

fmt:
	gofmt -w cmd internal
	npm --prefix web run format

# Keep the host suite sequential and independent of any configured database.
check-local: export GOMAXPROCS = 2
check-local:
	@files=$$(gofmt -l cmd internal) && { test -z "$$files" || { echo "$$files"; exit 1; }; }
	go vet ./cmd/... ./internal/...
	DB_HOST= go test -p 1 ./cmd/... ./internal/...
	node scripts/check-dependencies.mjs
	node --test --test-concurrency=1 scripts/network-control.test.mjs scripts/check-dependencies.test.mjs
	npm --prefix web run check
	npm --prefix web run lint
	npm --prefix web test -- --maxWorkers=1

check: docker-deps
	$(MAKE) docker-check

docker-deps:
	$(TOOLS) run --rm go go mod tidy
	$(TOOLS) run --rm frontend npm ci --prefer-offline --no-audit --no-fund
dependency-check:
	$(TOOLS) run --rm frontend node /app/scripts/check-dependencies.mjs
docker-fmt:
	$(TOOLS) run --rm go gofmt -w cmd internal
	$(TOOLS) run --rm frontend npm run format
fmt-check:
	$(TOOLS) run --rm go sh -c 'test -z "$$(gofmt -l cmd internal)"'
lint:
	$(TOOLS) run --rm lint golangci-lint run
	$(TOOLS) run --rm frontend npm run lint
	$(TOOLS) run --rm frontend npm run check
vet:
	$(TOOLS) run --rm go go vet ./...
vuln:
	$(TOOLS) run --rm go sh -c 'go run golang.org/x/vuln/cmd/govulncheck@v1.11.0 ./...'
	$(TOOLS) run --rm frontend npm audit --audit-level=high
test:
	$(TOOLS) run --rm go go test -race -count=1 ./...
	$(TOOLS) run --rm frontend npm test
	$(MAKE) infra-test
service-test:
	sh scripts/test-containers.sh service
e2e:
	sh scripts/test-containers.sh e2e
build:
	docker build --platform linux/amd64 -t shopping-list:local .
up:
	docker compose up -d --build --wait
down:
	docker compose down
logs:
	docker compose logs -f --tail=100
docker-check: dependency-check fmt-check lint vet vuln test service-test e2e build workflow-lint
infra-test:
	$(TOOLS) run --rm frontend node --test /app/scripts/network-control.test.mjs /app/scripts/check-dependencies.test.mjs
.PHONY: observe workflow-lint
observe:
	sh scripts/observe.sh
workflow-lint:
	docker run --rm --cpus 1 --memory 128m --memory-swap 128m -v "$(CURDIR):/repo:ro" -w /repo rhysd/actionlint:1.7.12 -no-color -ignore 'unexpected key "queue" for "concurrency" section' .github/workflows/*.yml

# Docker creates missing bind-mount parents as root. Keep the parent owned by
# the caller so fresh checkouts can also create the host-side E2E control files.
docker-deps docker-fmt fmt-check lint vet vuln test service-test e2e infra-test dependency-check: | cache-dirs
cache-dirs:
	mkdir -p .implementation/cache
