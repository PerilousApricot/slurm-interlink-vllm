#!/usr/bin/env python3
"""Generate random weights for the demo model from the committed config.json.

The demo only needs a servable LlamaForCausalLM; outputs are gibberish, but
routing / tunneling / failover behave identically.

Usage:  python3 generate-weights.py <model-dir>
Needs:  pip install --user torch transformers safetensors
"""
# torch/transformers are optional deps, checked at runtime
# pyright: reportMissingImports=none
import json
import os
import sys

mdir = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
try:
    import torch
    from safetensors.torch import save_file
    from transformers import LlamaForCausalLM
    from transformers.configuration_utils import PretrainedConfig
except ImportError as e:
    sys.exit(f"missing dependency ({e.name}): pip install --user torch transformers safetensors")

cfg = PretrainedConfig.from_pretrained(mdir)
torch.manual_seed(0)
model = LlamaForCausalLM(cfg)

state = {k: v.to(torch.bfloat16).contiguous() for k, v in model.state_dict().items()}
out = os.path.join(mdir, "model.safetensors")
save_file(state, out, metadata={"format": "pt"})
print(f"wrote {out} ({sum(v.numel() for v in state.values()) * 2 / 1e6:.0f} MB bf16)")
