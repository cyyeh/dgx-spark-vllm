# vLLM + llm chat CLI — operational Makefile
# Run `make help` for available targets.

VENV         := .venv
PY           := $(VENV)/bin/python
VLLM         := $(VENV)/bin/vllm
MODEL        := nvidia/Gemma-4-31B-IT-NVFP4
SERVED_MODEL := gemma4
TOOL_PARSER  := gemma4
HOST         := 127.0.0.1
PORT         := 8000
LOG          := vllm-serve.log
PIDFILE      := vllm-serve.pid
LLM_CONF     := $(HOME)/.config/io.datasette.llm/extra-openai-models.yaml
CODEX_LOCAL  := $(CURDIR)/.codex-local

.PHONY: help install serve start wait stop restart status logs chat ask ensure clean \
        codex claude-code test-codex test-claude setup-codex

help:
	@echo "vLLM + llm Makefile"
	@echo ""
	@echo "  make install        create .venv, install vllm + ninja, install llm (uv tool), wire llm to vllm"
	@echo "  make serve          start vllm server in background and wait until /health is ok"
	@echo "  make stop           stop the vllm server"
	@echo "  make restart        stop + serve"
	@echo "  make status         show pid + /health + /v1/models"
	@echo "  make logs           tail -f $(LOG)"
	@echo "  make chat           launch 'llm chat -m gemma4' (auto-starts server if down)"
	@echo "  make ask PROMPT=...   one-shot prompt via llm (auto-starts server if down)"
	@echo ""
	@echo "  make codex          launch codex CLI wired to local vllm (no global config touched)"
	@echo "  make claude-code    launch claude CLI wired to local vllm (no global config touched)"
	@echo "  make test-codex     non-interactive smoke test through codex -> vllm"
	@echo "  make test-claude    non-interactive smoke test through claude -> vllm"
	@echo "  make setup-codex    (re)write $(CODEX_LOCAL)/config.toml"
	@echo ""
	@echo "  make clean          remove $(PIDFILE) (keeps $(LOG))"

install:
	@command -v uv >/dev/null || { echo "uv not found — install from https://docs.astral.sh/uv/"; exit 1; }
	@[ -d $(VENV) ] || uv venv --python 3.12 $(VENV)
	VIRTUAL_ENV=$(CURDIR)/$(VENV) uv pip install --python $(PY) vllm ninja --torch-backend=cu130
	uv tool install --upgrade llm
	@mkdir -p $(dir $(LLM_CONF))
	@if [ ! -f $(LLM_CONF) ]; then \
	  printf -- '- model_id: gemma4\n  model_name: %s\n  api_base: http://%s:%s/v1\n  api_key: dummy\n  aliases: ["g4", "gemma"]\n' '$(MODEL)' '$(HOST)' '$(PORT)' > $(LLM_CONF); \
	  echo "wrote $(LLM_CONF)"; \
	else \
	  echo "$(LLM_CONF) already exists — leaving alone"; \
	fi
	@echo ""
	@echo "next:  make serve  (or: make chat — auto-starts server)"

serve: start wait

start:
	@if curl -sf http://$(HOST):$(PORT)/health >/dev/null 2>&1; then \
	  echo "server already healthy on port $(PORT)"; exit 0; \
	fi
	@if [ -f $(PIDFILE) ] && kill -0 $$(cat $(PIDFILE)) 2>/dev/null; then \
	  echo "vllm already running (pid $$(cat $(PIDFILE))) — still starting up, run 'make wait'"; exit 0; \
	fi
	@[ -x $(VLLM) ] || { echo "$(VLLM) not found — run 'make install' first"; exit 1; }
	@( PATH=$(CURDIR)/$(VENV)/bin:$$PATH nohup $(CURDIR)/$(VLLM) serve $(MODEL) \
	    --served-model-name $(SERVED_MODEL) $(MODEL) \
	    --quantization modelopt \
	    --tensor-parallel-size 1 \
	    --max-model-len 32768 \
	    --max-num-batched-tokens 4096 \
	    --kv-cache-dtype fp8 \
	    --gpu-memory-utilization 0.85 \
	    --enable-auto-tool-choice \
	    --tool-call-parser $(TOOL_PARSER) \
	    --host $(HOST) --port $(PORT) \
	    >$(LOG) 2>&1 & echo $$! > $(PIDFILE) )
	@echo "vllm starting (pid $$(cat $(PIDFILE))) — logs: $(LOG)"

wait:
	@printf "waiting for http://$(HOST):$(PORT)/health"
	@for i in $$(seq 1 240); do \
	  if curl -sf http://$(HOST):$(PORT)/health >/dev/null 2>&1; then echo " — ready"; exit 0; fi; \
	  if [ -f $(PIDFILE) ] && ! kill -0 $$(cat $(PIDFILE)) 2>/dev/null; then \
	    echo ""; echo "server process died — last 30 log lines:"; tail -30 $(LOG); exit 1; \
	  fi; \
	  printf "."; sleep 5; \
	done; \
	echo " — timeout after 20m"; exit 1

stop:
	@stopped=0; \
	if [ -f $(PIDFILE) ]; then \
	  pid=$$(cat $(PIDFILE)); \
	  if kill -0 $$pid 2>/dev/null; then \
	    echo "stopping pid $$pid (SIGTERM)"; \
	    kill -TERM $$pid 2>/dev/null || true; \
	    for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 $$pid 2>/dev/null || break; sleep 1; done; \
	    if kill -0 $$pid 2>/dev/null; then echo "SIGKILL"; kill -KILL $$pid 2>/dev/null || true; fi; \
	    stopped=1; \
	  fi; \
	  rm -f $(PIDFILE); \
	fi; \
	if pkill -TERM -f "vllm serve $(MODEL)" 2>/dev/null; then stopped=1; sleep 2; pkill -KILL -f "vllm serve $(MODEL)" 2>/dev/null || true; fi; \
	[ $$stopped -eq 1 ] && echo "stopped" || echo "not running"

restart: stop serve

status:
	@if [ -f $(PIDFILE) ] && kill -0 $$(cat $(PIDFILE)) 2>/dev/null; then \
	  echo "process : running (pid $$(cat $(PIDFILE)))"; \
	else \
	  pid=$$(pgrep -f "vllm serve $(MODEL)" | head -1); \
	  [ -n "$$pid" ] && echo "process : running (pid $$pid, no pidfile)" || echo "process : not running"; \
	fi
	@curl -sf http://$(HOST):$(PORT)/health >/dev/null 2>&1 && echo "health  : ok" || echo "health  : down"
	@curl -sf http://$(HOST):$(PORT)/v1/models 2>/dev/null | $(PY) -c 'import sys,json; [print("model   : %s (max_model_len=%s)" % (m["id"], m["max_model_len"])) for m in json.load(sys.stdin)["data"]]' 2>/dev/null || true

logs:
	@tail -f $(LOG)

chat: ensure
	@llm chat -m gemma4

ask: ensure
	@[ -n "$(PROMPT)" ] || { echo 'usage: make ask PROMPT="your question"'; exit 1; }
	@llm -m gemma4 "$(PROMPT)"

ensure:
	@curl -sf http://$(HOST):$(PORT)/health >/dev/null 2>&1 || $(MAKE) --no-print-directory serve

clean:
	@rm -f $(PIDFILE)
	@echo "removed $(PIDFILE); $(LOG) kept (delete manually if desired)"

# --- Coding agents wired to local vLLM -------------------------------------
# Wrapper-style: env / config is scoped to the spawned process only. Your
# default `claude` and `codex` invocations keep using the real Anthropic /
# OpenAI APIs.

setup-codex:
	@mkdir -p $(CODEX_LOCAL)
	@printf '%s\n' \
	  'model = "$(SERVED_MODEL)"' \
	  'model_provider = "local-vllm"' \
	  'approval_policy = "on-request"' \
	  'sandbox_mode = "workspace-write"' \
	  '' \
	  '[model_providers.local-vllm]' \
	  'name = "Local vLLM ($(MODEL))"' \
	  'base_url = "http://$(HOST):$(PORT)/v1"' \
	  'wire_api = "responses"' \
	  'env_key = "OPENAI_API_KEY"' \
	  > $(CODEX_LOCAL)/config.toml
	@echo "wrote $(CODEX_LOCAL)/config.toml"

codex: ensure setup-codex
	@CODEX_HOME=$(CODEX_LOCAL) OPENAI_API_KEY=dummy exec codex

claude-code: ensure
	@ANTHROPIC_BASE_URL=http://$(HOST):$(PORT) \
	 ANTHROPIC_API_KEY=dummy \
	 ANTHROPIC_AUTH_TOKEN=dummy \
	 ANTHROPIC_DEFAULT_OPUS_MODEL=$(SERVED_MODEL) \
	 ANTHROPIC_DEFAULT_SONNET_MODEL=$(SERVED_MODEL) \
	 ANTHROPIC_DEFAULT_HAIKU_MODEL=$(SERVED_MODEL) \
	 CLAUDE_CODE_MAX_OUTPUT_TOKENS=4096 \
	 exec claude

test-codex: ensure setup-codex
	@echo ">>> test-codex: prompting local vllm via codex exec"
	@set -e; \
	  out=$$(CODEX_HOME=$(CODEX_LOCAL) OPENAI_API_KEY=dummy \
	    codex exec --skip-git-repo-check \
	      "Reply with exactly the two letters: OK" 2>&1); \
	  printf '%s\n' "$$out" | tail -20; \
	  echo "---"; \
	  if printf '%s' "$$out" | grep -q "OK"; then \
	    echo "PASS: codex round-tripped through local vLLM"; \
	  else \
	    echo "FAIL: codex did not produce expected OK"; exit 1; \
	  fi

test-claude: ensure
	@echo ">>> test-claude: prompting local vllm via claude -p"
	@set -e; \
	  out=$$(ANTHROPIC_BASE_URL=http://$(HOST):$(PORT) \
	    ANTHROPIC_API_KEY=dummy ANTHROPIC_AUTH_TOKEN=dummy \
	    ANTHROPIC_DEFAULT_OPUS_MODEL=$(SERVED_MODEL) \
	    ANTHROPIC_DEFAULT_SONNET_MODEL=$(SERVED_MODEL) \
	    ANTHROPIC_DEFAULT_HAIKU_MODEL=$(SERVED_MODEL) \
	    CLAUDE_CODE_MAX_OUTPUT_TOKENS=4096 \
	    claude --bare -p "Reply with exactly the two letters: OK" 2>&1); \
	  printf '%s\n' "$$out"; \
	  echo "---"; \
	  if printf '%s' "$$out" | grep -q "OK"; then \
	    echo "PASS: claude-code round-tripped through local vLLM"; \
	  else \
	    echo "FAIL: claude-code did not produce expected OK"; exit 1; \
	  fi
