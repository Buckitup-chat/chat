.PHONY: apps-check apps-test check test test-brief recovery-acceptance ci-check ci-test too_long empty_db help assets

help:
	@clear
	@grep -E '^[a-zA-Z_-]+:' Makefile | cut -f1 -d: | sort

check: too_long apps-check
	mix deps.clean mime --build
	mix compile --warnings-as-errors --all-warnings
	mix format --check-formatted
	mix credo --strict
	mix deps.unlock --check-unused
	mix sobelow
	MIX_ENV=test mix dialyzer

## The libraries of apps/, each on its own: chat's compile and tests do not cover them
APPS := $(notdir $(wildcard apps/*))
apps-check: $(APPS:%=app-check-%)
apps-test: $(APPS:%=app-test-%)

app-check-%:
	cd apps/$* && MIX_ENV=test mix compile --warnings-as-errors --all-warnings

app-test-%:
	cd apps/$* && MIX_ENV=test mix test --warnings-as-errors --cover

## Files over 300 lines: fails on any lib/ or test/ file over the limit
too_long:
	mix too_long

## CI lint (dialyzer runs as its own CI step, with a cached PLT)
# cached _build may hold mime compiled with stale :mime types; rebuild before anything compiles
ci-check: apps-check
	mix deps.clean mime --build
	mix too_long
	mix compile --warnings-as-errors --all-warnings
	mix format --check-formatted
	mix credo --strict
	mix deps.unlock --check-unused
	mix sobelow

## CI tests on a clean checkout: assets, fresh test DBs, coverage gates
ci-test: apps-test
	mix deps.clean mime --build
	npm ci --prefix ./assets
	mix assets.deploy
	@# priv/static/app/ is the chat-frontend build (gitignored); SPA-serving tests only need a page
	test -f priv/static/app/index.html || { mkdir -p priv/static/app && \
		echo '<!doctype html><html><body>chat-frontend stub (CI)</body></html>' > priv/static/app/index.html; }
	rm -rf priv/test_db priv/test_admin_db
	mkdir -p priv/test_db priv/test_admin_db
	MIX_ENV=test mix ecto.create
	MIX_ENV=test mix ecto.migrate
	MIX_ENV=test mix coveralls.json --max-failures=3
	MIX_ENV=test mix coverage.dirs

test: apps-test
	rm -rf priv/test_db priv/test_admin_db
	mkdir -p priv/test_db priv/test_admin_db
	MIX_ENV=test mix ecto.create
	MIX_ENV=test mix ecto.migrate
	MIX_ENV=test mix test --max-failures=3 --cover

## Full suite, quiet: prints only a summary + one line per failure.
## Full output goes to _build/test_full.log. Pass extra args via ARGS="...".
test-brief:
	@rm -rf priv/test_db priv/test_admin_db _build/test_failures.txt
	@mkdir -p priv/test_db priv/test_admin_db
	@MIX_ENV=test mix do ecto.create --quiet, ecto.migrate --quiet > _build/test_full.log 2>&1 \
		|| { tail -n 40 _build/test_full.log; exit 1; }
	@MIX_ENV=test mix test --formatter Chat.Test.BriefFormatter $(ARGS) >> _build/test_full.log 2>&1; \
		status=$$?; \
		if [ -f _build/test_failures.txt ]; then cat _build/test_failures.txt; \
		else echo "Suite did not finish (exit $$status). Last log lines:"; tail -n 40 _build/test_full.log; fi; \
		exit $$status

## Recovery services end to end: the SDK harness against six local nodes (scripts/recovery_acceptance/README.md)
recovery-acceptance:
	MIX_ENV=dev mix compile
	node scripts/recovery_acceptance/run.mjs $(WORK)

coverage:
	MIX_ENV=test mix coveralls.html
	open ./cover/excoveralls.html

commit: check test
	lazygit
	

server:
	mix phx.server

iex:
	MIX_ENV=dev iex --sname chat --cookie chat -S mix phx.server --  --no-validate-compile-env

2nd_iex:
	DATA_DIR=priv/2nd/db PORT=4445 MIX_ENV=dev iex --sname chat2 --cookie chat -S mix phx.server --  --no-validate-compile-env

iex_like_prod:
	MIX_ENV=prod \
	PORT=4443 \
	DOMAIN=buckitup.app \
	SECRET_KEY_BASE=IGuZPUcM7Vuq1iPemg6pc7EMwLLmMiVA4stbfDstZPshJ8QDqxBBcVqNnQI6clxi \
	iex -S mix phx.server --  --no-validate-compile-env

assets:
	cp assets/node_modules/@lo-fi/webauthn-local-client/dist/bundlers/walc-external-bundle.js priv/static/
	mix assets.deploy

CHAT_FRONTEND_DIR ?= ../chat-frontend
DOMAIN ?= localhost:4444
frontend-build:
	cd $(CHAT_FRONTEND_DIR) && npm install --legacy-peer-deps && DOMAIN=$(DOMAIN) npm run build
	rm -rf priv/static/app
	cp -r $(CHAT_FRONTEND_DIR)/dist priv/static/app
frontend-update: frontend-build

deploy:
	git push gigalixir 

empty_db:
	rm -rf priv/db
	rm -rf priv/2nd/*
	rm -rf priv/admin_db
	rm -rf priv/admin_db_v2
	rm -rf priv/test_backup_db
	rm -rf priv/test_admin_db
	rm -rf priv/test_db
	rm -rf persistent

firmware: empty_db frontend-build
	rm -rf _build/prod
	MIX_TARGET=host mix do compile, assets.deploy

clean:
	mix phx.digest.clean
