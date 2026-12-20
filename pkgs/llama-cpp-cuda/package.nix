# nixpkgs-unstable's CUDA llama.cpp, unmodified so it substitutes from cache.nixos-cuda.org.
{unstable}: unstable.llama-cpp.override {cudaSupport = true;}
