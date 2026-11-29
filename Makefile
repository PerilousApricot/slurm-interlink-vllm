SHELL := /bin/bash
export PATH := $(HOME)/bin:$(PATH)

.PHONY: all checks l1 l2 l3 l4 l5 l6 test drain-test teardown rewire

# Build (or re-verify) the entire demo, in layer order. Idempotent:
# every step is safe to re-run against a live stack.
all: checks l1 l2 l3 l4 l5 l6

checks:
	@bash setup/00-checks.sh
l1:
	@bash setup/10-slurm.sh
l2:
	@bash setup/20-kind.sh
l3:
	@bash setup/30-interlink.sh
l4:
	@bash setup/40-vllm.sh
l5:
	@bash setup/50-gateway.sh
l6: test

# E2E: wait for the gateway to return HTTP 200 chat completions.
test:
	@bash setup/60-test.sh

# E2E + failover: kill the pod, verify the gateway drops, resubmit,
# verify recovery. (The layer-6 demonstration.)
drain-test:
	@DRAIN_TEST=1 bash setup/60-test.sh

# Tear down the whole stack (cluster, in-cluster releases, plugin, SLURM).
teardown:
	@bash setup/teardown.sh

# If you moved this repo to DEST, rewrite the absolute paths baked into
# the SLURM/interlink/vllm configs (no spaces in DEST).
rewire:
	@test -n "$(DEST)" || (echo "usage: make rewire DEST=/path/to/repo"; exit 1)
	@sed -i "s|/home/hermes/slurm-demo|$(DEST)|g" \
		slurm.conf interlink/SlurmConfig.yaml vllm/vllm-pod.yaml \
		interlink/start-plugin.sh interlink/stop-plugin.sh env.sh
	@echo "rewired configs to $(DEST)"
