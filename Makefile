SRC_DIR     ?= arbiter/arbiter/src
DOC_DIR     ?= docs/docs/docs-arbiter

# Release output directories. Test binaries are built here too (see arbiter-test)
# so that nothing executable is ever left in the source tree.
REL_DIR     ?= release-arbiter
TEST_ARGS   ?=

GIT_URL     ?= https://github.com/Selector0073/Varden/
GIT_COMMIT  ?= $(shell git rev-parse HEAD 2>/dev/null || echo main)

# The Rust networking library both halves are built against. It ships a prebuilt
# static archive and headers rather than sources, so "using it" means linking the
# archive and carrying the headers along for whoever builds next.
RATS_DIR    ?= librats
RATS_LIB     = $(RATS_DIR)/librats.a
RATS_INCLUDE = $(RATS_DIR)/include


.PHONY: help cleaner clean-arbiter clean-app \
        release-arbiter arbiter-test docs-arbiter \
        release-app app-run app-test \
        docs-run docs-build


help:
	@echo "cleaner - clear all folders of old instances"
	@echo ""
	@echo "    ARBITER"
	@echo "release-arbiter - create a \"release-arbiter\" folder with files ready for execution on server"
	@echo "arbiter-test - to run tests"
	@echo "docs-arbiter - generate auto docs"
	@echo ""
	@echo "    APP"
	@echo "release-app - create a \"release-app\" folder with files ready for execution on client"
	@echo "app-run - to run project live"
	@echo "app-test - to run tests"
	@echo ""
	@echo "    DOCS"
	@echo "docs-run - to run live docs arbiter"
	@echo "docs-build - to build docs"



# Each release target cleans only its own directory. They used to share this
# target, which meant `make release-arbiter release-app` deleted the first
# release while building the second.
cleaner: clean-arbiter clean-app

clean-arbiter:
	@echo "Cleaning release-arbiter..."
	@rm -rf release-arbiter

clean-app:
	@echo "Cleaning release-app..."
	@rm -rf release-app

cleaner-docs:
	@rm -rf docs/docs/$(DOC_DIR)



docs-arbiter:
	@mkdir -p $(DOC_DIR)
	@for m in $(wildcard $(SRC_DIR)/*.nim); do \
		echo ">> nim doc $$m"; \
		nim doc --index:on --hints:off \
			--git.url:$(GIT_URL) --git.commit:$(GIT_COMMIT) --git.devel:main \
			--outdir:$(DOC_DIR) $$m || exit 1; \
	done
	@echo ">> buildIndex"
	nim buildIndex -o:$(DOC_DIR)/theindex.html $(DOC_DIR)
	@echo "Готово: $(DOC_DIR)/theindex.html"



# The binaries are built by `nimble release` (see arbiter_nim.nimble), which links
# librats statically -- so the archive does not need to ship beside them. The
# headers do: they are what the next build and any debugging session read, and
# `librats/include` is the only copy of them.
release-arbiter: clean-arbiter
	@test -f $(RATS_LIB) || { echo "missing $(RATS_LIB)"; exit 1; }
	@echo "Creating arbiter release..."
	@mkdir -p release-arbiter
	@cp -a arbiter/scripts/. release-arbiter/
	@echo "Building arbiter..."
	@cd arbiter/arbiter && nimble release
	@echo "Copying librats..."
	@mkdir -p release-arbiter/$(RATS_DIR)
	@cp -a $(RATS_LIB) release-arbiter/$(RATS_DIR)/
	@cp -a $(RATS_INCLUDE) release-arbiter/$(RATS_DIR)/
	@echo "Arbiter release created successfully"



app-test:
	@cd client && cargo clippy

# Test binaries are built into release-arbiter/, never beside their sources:
# `arbiter/scripts/init.sh` copies every file it finds there to `/opt/arbiter`,
# so an executable left in src/ would ship to production. Each test imports
# modules by their src-relative name (`import service`, `import wire/node`),
# which is why --path is passed rather than the sources being moved.
arbiter-test: release-arbiter
	@cd $(SRC_DIR) && nim c -r --path:. --hints:off --warnings:off \
		-o:$(CURDIR)/$(REL_DIR)/service_test $(TEST_ARGS) service_test.nim
	@cd $(SRC_DIR) && nim c -r --path:. --hints:off --warnings:off \
		-o:$(CURDIR)/$(REL_DIR)/mailer_test $(TEST_ARGS) mailer_test.nim
	@cd $(SRC_DIR)/wire && nim c -r --path:.. --hints:off --warnings:off \
		-o:$(CURDIR)/$(REL_DIR)/two_nodes $(TEST_ARGS) two_nodes.nim
	@cd $(SRC_DIR)/wire && nim c -r --path:.. --hints:off --warnings:off \
		-o:$(CURDIR)/$(REL_DIR)/ffi_smoke $(TEST_ARGS) ffi_smoke.nim



# The client is a Rust binary that links the same archive, so the copy beside it
# is the one to use: `release-app` is self-contained and can be moved to the
# machine that runs the client.
release-app: clean-app
	@test -f $(RATS_LIB) || { echo "missing $(RATS_LIB)"; exit 1; }
	@echo "Building app release..."
	@(cd client && cargo build --release)
	@mkdir -p release-app
	@cp client/target/release/aurora-client release-app/
	@echo "Copying librats..."
	@mkdir -p release-app/$(RATS_DIR)
	@cp -a $(RATS_INCLUDE) release-app/$(RATS_DIR)/
	@echo "App release created successfully"

app-run:
	@cd client && cargo run

docs-run: docs-arbiter
	@echo "Running docs server..."
	@cd docs && poetry run mkdocs serve

docs-build: docs-arbiter
	@echo "Building docs..."
	@cd docs && poetry run mkdocs build
