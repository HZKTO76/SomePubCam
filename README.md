# SomeCam style packs

Files the SomeCam app downloads when a style that needs them is chosen (they are not in the APK). The app checks each
file's size and SHA-256 before use.

| Pack | File | Size | SHA-256 |
|---|---|---|---|
| depth_v2s v1 (The Last of Us Part II, Grand Theft Auto VI looks) | depth_v2s/v1/depth_anything_v2_small_fp16.tflite | 49538304 | b271f936562c60a8e1c8543358220bbe136ce4759bb8b2a83a5cb70cc275e75a |

## Licences

- Depth Anything V2 Small: the checkpoint is Apache-2.0 (https://github.com/DepthAnything/Depth-Anything-V2,
  https://huggingface.co/depth-anything/Depth-Anything-V2-Small); the TFLite export is MIT. The fp16 weights here are made by
  SomeCam's tools/make_depth_pack_fp16.py (float32 constants stored as float16 with DEQUANTIZE ops, graph unchanged).
