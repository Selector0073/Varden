SHELL := /bin/sh

SRC_DIR    ?= arbiter/arbiter/src
DOC_DIR    ?= docs/docs/docs-arbiter

GIT_URL    ?= https://github.com/Selector0073/Varden/
GIT_COMMIT ?= $(shell git rev-parse HEAD 2>/dev/null || echo main)

.PHONY: help cleaner \
        release-arbiter arbiter-test docs-arbiter \
        release-app connector-keygen app-run app-test \
        docs-run docs-build

help:
	@echo "cleaner          - clear build artifacts and generated docs"
	@echo ""
	@echo "    ARBITER"
	@echo "release-arbiter  - create a \"release-arbiter\" folder with files ready for execution on server"
	@echo "arbiter-test     - run arbiter test suite"
	@echo "docs-arbiter     - generate auto docs"
	@echo ""
	@echo "    APP"
	@echo "release-app      - create a \"release-app\" folder with files ready for execution on client"
	@echo "connector-keygen - generate a client identity for the arbiter connector"
	@echo "app-run          - run client project live"
	@echo "app-test         - run client tests and clippy lints"
	@echo ""
	@echo "    DOCS"
	@echo "docs-run         - run live docs server"
	@echo "docs-build       - build static docs"

cleaner:
	@echo "Cleaning..."
	@rm -rf release-arbiter release-app $(DOC_DIR)
	@echo "Cleaning successful"

arbiter-test:
	@echo "Running arbiter tests..."
	@(cd arbiter/arbiter && nimble test)

docs-arbiter:
	@echo "Generating arbiter docs..."
	@rm -rf $(DOC_DIR)
	@mkdir -p $(DOC_DIR)
	@files='$(wildcard $(SRC_DIR)/*.nim)'; \
	if [ -z "$$files" ]; then \
		echo "No .nim files found in $(SRC_DIR)" >&2; \
		exit 1; \
	fi; \
	for m in $$files; do \
		echo ">> nim doc $$m"; \
		nim doc --index:on --hints:off \
			--git.url:$(GIT_URL) --git.commit:$(GIT_COMMIT) --git.devel:main \
			--outdir:$(DOC_DIR) "$$m" || exit 1; \
	done
	@echo ">> buildIndex"
	@nim buildIndex -o:$(DOC_DIR)/theindex.html $(DOC_DIR)
	@echo "Done: $(DOC_DIR)/theindex.html"

release-arbiter:
	@echo "Creating arbiter release..."
	@rm -rf release-arbiter
	@mkdir -p release-arbiter
	@cp -a arbiter/scripts/. release-arbiter/
	@echo "Building arbiter..."
	@(cd arbiter/arbiter && nimble release)
	@echo "Arbiter release created successfully"

release-app:
	@echo "Building app release..."
	@rm -rf release-app
	@(cd client && cargo build --release)
	@mkdir -p release-app
	@cp client/target/release/varden-client release-app/
	@cp client/target/release/varden-connector release-app/
	@echo "App release created successfully"

connector-keygen:
	@echo "Generating a client identity for the arbiter connector..."
	@(cd client && cargo run --release --bin varden-connector -- keygen)

app-run:
	@(cd client && cargo run)

app-test:
	@(cd client && cargo test && cargo clippy --all-targets -- -D warnings)

docs-run: docs-arbiter
	@echo "Running docs server..."
	@(cd docs && poetry run mkdocs serve)

docs-build: docs-arbiter
	@echo "Building docs..."
	@(cd docs && poetry run mkdocs build)