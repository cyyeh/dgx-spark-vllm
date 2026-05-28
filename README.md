# vllm

Operational scripts for running [vLLM](https://github.com/vllm-project/vllm) serving
`nvidia/Gemma-4-31B-IT-NVFP4` on an NVIDIA GB10 DGX Spark, wired up to Simon
Willison's [`llm`](https://llm.datasette.io/) CLI for chat.

Everything goes through `make`. See `make help` for the full target list.

## Prerequisites

- NVIDIA GPU with CUDA 13 (built for Blackwell sm_121 / GB10)
- [`uv`](https://docs.astral.sh/uv/) on `$PATH`
- ~80 GB free disk for the model weights

## Quickstart

```sh
make install   # .venv + vllm + ninja + llm CLI + llm→vllm wiring
make chat      # auto-starts the server, drops into `llm chat -m gemma4`
```

## Common targets

| target          | what it does                                                  |
| --------------- | ------------------------------------------------------------- |
| `make serve`    | start vLLM in the background, wait until `/health` is ok      |
| `make stop`     | stop the server (SIGTERM, then SIGKILL after 10s)             |
| `make restart`  | `stop` + `serve`                                              |
| `make status`   | pid + `/health` + `/v1/models`                                |
| `make logs`     | `tail -f vllm-serve.log`                                      |
| `make chat`     | `llm chat -m gemma4` (auto-starts server)                     |
| `make ask PROMPT="..."` | one-shot prompt through `llm`                         |
| `make clean`    | remove the pid file (keeps the log)                           |

## Server config

The defaults live at the top of the `Makefile`:

- model: `nvidia/Gemma-4-31B-IT-NVFP4`
- bind: `127.0.0.1:8000`
- `--quantization modelopt --kv-cache-dtype fp8`
- `--max-model-len 8192 --max-num-batched-tokens 4096`
- `--gpu-memory-utilization 0.85`

## License

MIT — see [LICENSE](LICENSE).
