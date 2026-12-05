# LUMIX 数据来源与权利

数据来自用户提供的 `LumixAnalyze` 资料，原始程序为 SILKYPIX Developer Studio 8 SE **8.0.31.1**，所选数据属于 DC-S1M2 的 SDR Photo Style。

| 来源或归档 | 版本与大小 | SHA-256 |
|---|---|---|
| `SILKYPIX8` 框架 | 8.0.31.1，32,343,344 字节 | `63738fb40fc09a340bceaae351fc41a699601c50d22a9b4a990bd34ed22b826b` |
| [source.zip](source.zip) | 清单 schema 1 | `df9883104662331dad3c8630aae5a4afcc4f60c4678106c70336840ca1dd4cef` |
| [pipeline.zip](pipeline.zip) | 清单 schema 2 | `be107bd04f45d24f48bcf7f1211b8fb9063cf588a11ee8f1234de470ca5e0405` |

当前产品颜色 revision 5 使用的原厂阶段期望另保存在[固定颜色夹具](../../tests/fixtures/lumix/README.md)；来源框架与上表相同，归档 schema 和产品渲染 revision 分别管理。

归档哈希同时记录在 [SHA256SUMS](SHA256SUMS)。归档清单保存原始 `.s3d`、解码网格、运行时资源及独立原程序样本的对应哈希。

原始报告与提取脚本的历史来源为 `GlassCam-research` 提交 `799f5a6a560a7be4c3a520b0f5359a9e1758a53b` 中的 `docs/reports/lumix/ANALYSIS.md`、`docs/reports/lumix/ANALYSIS_REVIEW.md`、`tools/reverse-engineering/` 和 `evidence/`。当前主题说明与必要阶段来源位于研究仓库的 `docs/native-parity/`，不依赖保留旧报告或生成器的工作树副本。

所有数据保留原权利人的所有权；本文只记录来源，不授予额外使用或再分发权利。GlassCam 分发自包含运行时数据归档，不分发源可执行文件、原始框架或 Rosetta 依赖。
