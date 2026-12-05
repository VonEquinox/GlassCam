# FFCS 数据来源与权利

当前参考材料为用户提供的 **FFCS 0.2.0**，来自私有仓库 `VonEquinox/GlassCam` 的 `ffcs-technical-delivery-20261011`，固定源提交为 `c4b3383da838ea607bcc37d2776b90c8770795f6`。

| 材料 | 版本与校验记录 |
|---|---|
| [source.zip](source.zip) | 原始普通 Git 归档，88,509,373 字节 |
| 归档 Git blob | `4efa7a4e3eceaf3dae19939e90474a1b6fcc1820` |
| 归档 SHA-256 | `ebc7a783280aeeea73791cdd40fcccb30c2b9648061616c96d4a1f9b1decff6c` |
| [交付清单](validation/delivery_manifest.json) | 115 项原始交付文件，包含 50 张原生 LUT 与两个 ICC 文件 |
| 运行时 LUT | [SHA-256 清单](../../scripts/ffcs_native_SHA256SUMS) |
| 应用固定样本 | [tests/fixtures/ffcs](../../tests/fixtures/ffcs/README.md)，保留各版本的独立来源 |

当前 revision 3 的原始整数网格来自用户提供的 `RFCEX30Ins81200.dmg`，目标为 RAW FILE CONVERTER EX 3.0／SILKYPIX 8.1.20.0。框架 SHA-256 为 `a0bdc416748549eada3086c4fa92015912ca6acc4b07b721f38bd2aa95af61b9`；原包 SHA-256 为 `2e16c11f901b8f656bc8ee80cf53afd50553081d7f47ee860e777460adc50a2a`。

[mapping.zip](mapping.zip) 的 SHA-256 为 `51f0049f5f55732523176a3fccc120ea8a068d4fbbc5658f21fabec9d56b22d6`。归档中的 `manifest.json` 固定每张原始 `.s3d`、原厂解码网格及无损包装文件的哈希；资源来自原程序的独立读取，保留全部保护节点与 UInt16 值。采集、对照及冻结方法保存在 `GlassCam-research/tools/native-parity/`；产品归档和固定样本自包含，研究侧已精简的原采集目录不承担运行时依赖。

最初接入参考提交为 `3c0a85eeb3893764ae92fc0fe52ebb62fd9f6ac5`。旧 0.1.0 归档可从提交 `d5145c5e8f59522ed6e3905c7d42a41d0e144994` 的 `GlassCamPrototype/reference_ffcs/source.zip` 恢复，其 Git blob 为 `ecc0ebc69b94d10f8b3f63cac5659d58886efeea`，SHA-256 为 `bc8c9b4d7691f3ecef03a79e3b1a7ddd8364647e97877ee02ceefa8e50e2ea02`。

保留的参考源码、资源元数据与交付清单使用原始内容。上游文档、测试、打包文件和历史报告保存在固定 `source.zip` 中；来源校验仍核对完整交付清单，未展开的文件直接从归档校验。`scripts/materialize_ffcs_reference.py` 只展开当前参考实现需要的文件。

迁出前材料的身份由产品提交 `1eac23801da57b4b6b4fd13cff9037cc062c8afb` 保留。历史二进制清单与调查工具的来源为研究仓库提交 `799f5a6a560a7be4c3a520b0f5359a9e1758a53b` 中的 `upstream/ffcs/`、`tools/reverse-engineering/` 和 `evidence/`；当前工作树使用 `tools/native-parity/`，重复交付材料仍可从本目录固定 `source.zip` 读取。

原厂数据与参考源码保留各自的权利与许可，统一分发说明见 [NOTICE](../../NOTICE.md)。
