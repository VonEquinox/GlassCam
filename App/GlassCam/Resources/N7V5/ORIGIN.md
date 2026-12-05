# N7V5 权重来源与校验

本目录包含 GlassCam 随应用分发的 `N7-M v5` 推理权重及其元数据，对应协议 `n7-camera-linear-2x-v5`。

## 来源

权重来自研究仓库 `GlassCam-research` 中 `GlassCam-SR-Next` 的训练检查点 `step-00008624.pt`，提取其 `state["ema"]` 分支并由 `GlassCam-research/tools/n7v5_export/export_n7v5.py` 导出为 IEEE-754 小端 `float16` 二进制包。

| 项目 | 记录 |
|---|---|
| 协议 | `n7-camera-linear-2x-v5` |
| 模型规格 | `N7-M v5`（`widths=(64, 96, 128, 192, 256)`，含 `refine_2x`） |
| 源检查点步数 | `8624`（`state["ema"]`） |
| 源检查点 SHA-256 | `0bb336fc8801f21de935233746ad80c90a80e90bb383e6aff49d23b68530ee08` |
| 张量数 / 参数量 | `184` 个张量，`14,953,214` 参数（`frame_check`: `23,523`；`prior`: `14,929,691`） |

## 导出文件与校验

| 文件 | 大小 / 格式 | SHA-256 |
|---|---|---|
| [n7v5-m-ema-fp16.bin](n7v5-m-ema-fp16.bin) | `29,926,086` 字节，`N7V5` v1（64 字节对齐 `float16`） | `f17bba38251468449b4852b57d82c938f9c8b41963685191f3ff15092377b962` |
| 权重负载区间（偏移 `19456` 至文件尾） | `29,906,630` 字节 | `ecceeb2f8b90598c510d68ae8e0b1cb3826bab2fde43760996983e26b34611d5` |
| [manifest.json](manifest.json) | UTF-8 JSON 摘要与校验清单 | `9ba105b3b43d201917f40bf4970c3ce6720648a2b8cd7e185bc33b66576e8354` |

## 权利与分发

权重由本项目自行训练并归本项目所有，随应用内部分发；统一许可与声明见 [NOTICE](../../../../NOTICE.md)。
