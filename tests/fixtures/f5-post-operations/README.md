# F5 镜头操作参考数据

固定 DNG 输入及其调色前 RGBA 输出，覆盖 RGB GainMap、GainMap 与 WarpRectilinear 的顺序、局部通道广播和 HDR 增益。输出布局为从上到下的 RGBA Float32 小端，输入像素为 `[0.02, 0.04, 0.06, 1]`；宽高取各 DNG 的 ActiveArea。

参考清单的 `revision` 为 `1`。输出冻结自提交 `715030ed6a207ade57ac2d9c35fcaa094f34f941` 的 `f5_output_strip`；源提交标识原数值实现，独立生成器曾位于 `GlassCam-research` 的实验快照。`reference.json` 记录源提交、布局和逐文件 SHA-256。固定数据用于保留旧参考的镜头操作结果，当前产品测试直接调用曲率输出实现，不再编译或运行旧样条输出路径。

原生成入口为实验快照中的 `FreezePostReference.swift`，当时通过下面的测试名导出：

```sh
GLASSCAM_REFERENCE_OUTPUT="$OUTPUT_DIR" swift test -c release --build-system native --filter freezePostOperationReference
```

正常测试读取本目录的六组 DNG／RGBA，不执行生成器；消费入口是 [F5CurvatureOutputTests](../../../Packages/GlassCamKit/Tests/F5Tests/F5CurvatureOutputTests.swift) 的 `orderedPostOperations_matchFrozenReference`，线性光容差为 `2e-5`。另一个同组测试确认这些 Stage3 操作不重复进入 RAW 预测。

## 已知限制

原实验快照与 `FreezePostReference.swift` 已退出研究工作树，上面的命令仅记录原生成方式。恢复参考实现的提交不自动恢复该独立生成器；重新生成需要另行建立同版本工具和仓库外的新输出目录。
