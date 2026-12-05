# MoonDelta（1.0 之前）

MoonDelta 是一个以内存方式运行的 MoonBit 库，用于在输入事实发生变化时维护有限、正向 Datalog 规则的推导结果。CLI 读取一条 JSON 轨迹，并在初始化及每次更新后输出完整关系快照。它不是持久化数据库，也不是经过形式化验证的实现。

公共 API 仍可能发生不兼容变更，因此项目尚未作出 1.0 版本所代表的兼容性承诺。

## 运行 diamond 示例

在此模块目录中执行，且需将 `moon` 加入 `PATH`：

```sh
moon version --all
moon check --target wasm-gc
moon build --target wasm-gc
moon test --target wasm-gc
moon run cmd/moondelta -- examples/diamond.json
python tools/verify.py
```

开发工具链为 `moon 0.1.20261016`（`1af328f`）、`moonc v0.10.16+b1a0e846e`，目标平台为 Wasm-GC。`moon.mod` 声明依赖 `moonbitlang/x@0.5.5`，供 CLI 进行文件访问和进程退出；引擎仅使用 MoonBit core。首次使用时，需要已填充的 MoonBit 软件包缓存或可访问软件包注册表。只有独立预言机需要 Python，CLI 本身不需要。示例中的第一次删除会移除一条通往 `d` 的路径；另一条路径仍能支持它。下一次删除会切断进入 `d`/`e` 循环的最后一条路径。循环内部的结构可达性仍然存在，但从外部种子出发的存活性不再存在。

## 安装和使用

将库添加到使用方模块：

```sh
moon add icyaaaww/moondelta
```

在使用方软件包的 `moon.pkg` 中导入该库：

```moonbit
import {
  "icyaaaww/moondelta" @moondelta,
}
```

[库示例](#library) 展示了如何构造规则、更新数据库并获取快照。附带的 CLI 作为检出代码中的示例提供；此版本不承诺提供单独安装的 CLI 二进制文件。

## JSON 格式约定

```json
{"version":1,"rules":[{"head":["reach","$x","$y"],"body":[["edge","$x","$y"]]}],"facts":[["edge","a","b"]],"updates":[{"label":"remove","add":[],"remove":[["edge","a","b"]]}]}
```

该轨迹对应的结果为：

```json
{"version":1,"steps":[{"label":"initial","relations":{"edge":[["a","b"]],"reach":[["a","b"]]}},{"label":"remove","relations":{"edge":[],"reach":[]}}],"final":{"edge":[],"reach":[]}}
```

- 原子是由字符串组成的非空数组：包含一个非空谓词名称，后接零个或多个参数。每个谓词在整条轨迹中必须保持相同元数。在规则参数中，任何以 `$` 开头的字符串都表示变量；其他字符串均为常量。事实中不得包含变量。重复变量会约束其取值相等。头部中的每个变量都必须出现在体部中。体部可以为空，但头部必须不含变量。
- `facts` 是显式输入（EDB），与推导闭包相互独立。更新会根据**旧 EDB**检查两个操作列表。删除不存在或仅由推导得到的事实、添加已存在的输入事实、初始事实重复、重复操作以及两个列表交叉重叠，都会报错。已有的仅推导事实可以获得显式支持。类型化更新 API 在批次无效时会保持数据库不变。
- 所有示例中显示的字段都是必需字段。未知字段、重复对象键、错误的 JSON 类型、元数不一致以及不安全规则都会被拒绝。更新标签是字符串，且不要求唯一。无效的 CLI 输入会产生诊断信息并以非零状态退出，不会输出部分轨迹。
- 输入中任何位置声明的所有谓词，都会出现在每个快照中，包括那些直到后续更新才首次使用的谓词。空关系表示为 `[]`；真正的零元关系表示为 `[[]]`。行唯一，并按 Unicode 标量值的字典序排序；谓词键也按相同规则排序。不支持否定、算术、聚合、函数构造或规则变更。

<a id="library"></a>
## 库

在 `moon.pkg` 中导入 `"icyaaaww/moondelta"`。公共类型 `Atom`、`Rule` 和 `Fact` 使用只读数组。`Database::new` 会验证规则并物化最小闭包。`update` 接受一个原子批次；`snapshot` 返回一个新的 JSON 值，不受后续修改影响。`run_json` 是处理整条轨迹的一站式入口。

0.3 起提供不经过 JSON 的查询接口：`query(pattern)` 按模式返回当前闭包中匹配的行（以 `$` 开头的项为变量，重复变量需取值相同；结果唯一且已排序；未知谓词或元数不符时抛出 `InputError`），`contains(fact)` 判断事实当前是否为真，`is_input(fact)` 判断事实是否为显式输入，`predicates()` 返回已声明谓词的有序列表。

```moonbit
fn example() -> Json raise {
  let r : @moondelta.Rule = {
    head: { predicate: "seen", terms: ["$x"] },
    body: [{ predicate: "item", terms: ["$x"] }],
  }
  let db = @moondelta.Database::new([r], [])
  db.update(add=[{ predicate: "item", values: ["a"] }], remove=[])
  // 按模式查询：返回 [["a"]]
  let _rows = db.query({ predicate: "seen", terms: ["$x"] })
  db.snapshot()
}
```

## 维护算法与限制

关系以不可变元组的哈希集合存储，并按谓词分区；闭包中的每个关系还为每一列维护“取值 → 行集合”的哈希索引，插入和删除时同步更新。插入时，前沿只包含新变为真的元组。每个元组会驱动按其谓词索引的规则位置。其余体部原子与当前闭包进行连接：每一层都利用常量和已绑定变量查询列索引，选出候选行最少的原子优先展开（贪心、感知绑定的连接顺序）；任一剩余原子没有候选行时，整个连接立即失败。新头部去重后成为下一轮前沿，直到不再产生新元组。没有变量且体部为空的规则会为初始前沿提供种子。

删除采用 delete/rederive（DRed）策略。从 EDB 中先撤销批次中的所有删除项后，基于**旧**闭包传播潜在丢失。仍有显式支持的元组构成支持边界。将整个候选集从闭包中移除，然后仅针对候选集中的头部检查是否仍存在满足规则的见证；此时头部变量已绑定为对应候选元组。重新插入这些有见证支持的种子，并传播仅限于候选集的前沿。因此，替代路径可以恢复元组，但循环不能充当自己的起始见证。最后，针对恢复后的闭包处理所有添加项。更新不会从 EDB 重新物化全部规则。

本实现面向检查和规模较小的有限输入。连接只使用单列索引和贪心顺序，没有多列复合索引、基于代价的连接优化器、持久化、线程间事务隔离或资源配额。递归闭包和候选集可能扩展到接近整个数据库。宽连接可能枚举大量见证，深层嵌套规则体会使用调用栈，输出所有快照所需的内存与快照总大小成正比。除 [验收](docs/ACCEPTANCE.md) 中按固定协议记录的测量结果外，本实现不作性能或采用情况方面的宣称。`moon test` 包含随机差分测试：300 个随机程序、每个 8 次随机批量更新，每一步都与测试内独立的朴素求值器比对。独立重算测试工具会检查有限示例，但不构成形式化证明；参见 [验收](docs/ACCEPTANCE.md)。

当此模块是独立 `icyaaaww/moondelta` 仓库的根目录时，[CI 工作流](.github/workflows/ci.yml) 会运行。当 `moondelta/` 嵌套在父级 `dsh-soul` 仓库中时，GitHub 不会发现此工作流；在这种布局下，请手动运行上述命令。

## 许可证

MIT。完整声明见 [LICENSE](LICENSE)。MoonBit 工具链及其依赖各自遵循其自身许可证。
