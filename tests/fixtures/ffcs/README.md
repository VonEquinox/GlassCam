# FFCS 数值夹具

`ffcs-v020-stage-goldens.json` 来自固定 FFCS 0.2.0 Python 参考实现，记录输入、逐阶段结果及参考源码哈希。上游版本与归档哈希见 [FFCS 来源](../../../vendor/ffcs/ORIGIN.md)。

历史生成命令如下，使用主仓库提交 `77d2507` 中的原始脚本与当时匹配的参考资源，在研究环境的旧目录布局中运行：

```sh
python GlassCamPrototype/tools/verify_ffcs_v020.py --source GlassCamPrototype/reference_ffcs --generate
```

当前测试只消费冻结文件；生成过程不属于测试。迁移前原件保存在主仓库提交 `eb4e551`，可从仓库根目录恢复：

```sh
git show eb4e551:GlassCamPrototype/validation/ffcs-v020-stage-goldens.json > tests/fixtures/ffcs/ffcs-v020-stage-goldens.json
```

消费入口为 [FFCS 参考测试](../../numeric/test_ffcs_source.py)及其[参考支持模块](../../numeric/support/verify_ffcs_v020.py)。

## 当前原厂整数映射

`native-mapping-vectors.zip` 对应 render revision 3，SHA-256 为 `bee57df3e36a8a66ae4bf0a1dc0565bf5ef3b1bd9dfc981f2ae1e84d16fb652a`。原厂为 RFC EX 3.0／SILKYPIX 8.1.20.0，框架哈希、原始输入／输出哈希及样本索引记录在归档清单中。

夹具覆盖全部原始资源的 Normal2／Normal2Fixed 分派、`sigma = 0.5055` 和工作白值 `20000`。整数期望来自原厂实际输出；浮点输入／期望仅按原表 gamma 和标准 sRGB 传递函数转换单位，不运行产品算法。旧 FFCS 0.2.0 golden 保持不变。

原厂向量的冻结方法保存在 `GlassCam-research/tools/native-parity/freeze_production_color.py`。下面记录其参数关系；`EVIDENCE` 必须是含完整独立原厂输入／输出的新采集目录，`FIXTURE_PRODUCT_ROOT` 是仓库外专用的候选目录，并具有工具需要的产品目录布局：

```sh
python tools/native-parity/freeze_production_color.py \
  --evidence "$EVIDENCE" --product "$FIXTURE_PRODUCT_ROOT"
```

消费入口为 [原厂映射与生产浮点桥测试](../../numeric/test_ffcs_native_mapping.py)。归档中的输入与期望自包含，测试不访问研究侧原始矩阵。

## 已知限制

研究目录中完整的 `input.bgr16`、各表原始网格／像素输出及展开资源已不齐备，不能直接从保留的小摘要重新冻结这份归档。`freeze_production_color.py` 会覆盖目标目录中的同名资源和向量，也会处理 HNCS；不得把当前产品目录当作未审查候选的生成目标。
