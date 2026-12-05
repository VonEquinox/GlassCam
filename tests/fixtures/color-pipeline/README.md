# 色彩管线兼容夹具

`color-pipeline-v1-exposure.json` 冻结 HDR 曝光审计前生产 Swift 管线对固定 Float32 HDR TIFF 的输出，对应 `pipelineRevision = 1` 和 HNCS 12／FFCS 2／LUMIX 4 的颜色版本。源文件 SHA-256 保存在 JSON 的 `sourceSHA256` 中；测试入口是 [ColorChainTests.swift](../../../Packages/GlassCamKit/Tests/ImagingCoreTests/ColorChainTests.swift)。

测试按 `ColorChainFixture` 的固定颜色序列构造 Float32 TIFF 输入，读取本目录冻结的灰色／饱和色期望；原源文件哈希作为来源记录，测试不从研究仓库读取该 TIFF。当前 13／3／5 颜色版本使用各自独立 oracle。

生成方式是运行旧生产管线后采集曝光结果，原始单独生成命令未随夹具保存。该夹具约束无版本配方的原曝光与颜色契约，不能用当前被测实现重新生成。需要恢复时，从仓库根目录读取已冻结版本：

```sh
git show eb4e551:GlassCamPrototype/tests/fixtures/color-pipeline-v1-exposure.json > tests/fixtures/color-pipeline/color-pipeline-v1-exposure.json
```

版本兼容与曝光顺序见 [图像管线与成片导出](../../../docs/image-pipeline.md)。
