# nixpkgs' CUDA llama.cpp, unmodified so it substitutes from cache.nixos-cuda.org.
# Any change here (capabilities, src pin) means a CUDA compile, and the update bot
# then holds nixpkgs-cuda back for good (CACHE_GATED in update_bot.py).
{nixpkgsCuda}:
nixpkgsCuda.llama-cpp.override {cudaSupport = true;}
