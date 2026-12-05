# MoonDelta

[![CI](https://github.com/icyaaaww/moondelta/actions/workflows/ci.yml/badge.svg)](https://github.com/icyaaaww/moondelta/actions/workflows/ci.yml)
[![mooncakes](https://img.shields.io/badge/mooncakes-icyaaaww%2Fmoondelta-blue)](https://mooncakes.io/docs/icyaaaww/moondelta)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

MoonDelta 是一个以内存方式运行的 MoonBit 增量 Datalog 库：当输入事实发生变化时，它维护有限、正向 Datalog 规则的推导结果，而不是每次从头重算。插入采用半朴素（semi-naive）求值，删除采用 delete/rederive（DRed）策略，能正确处理递归、多条替代推导路径以及“循环不能自证存在”等情况。

> 当前版本 **0.3.0**（1.0 之前）。公共 API 仍可能发生不兼容变更。它不是持久化数据库，也不是经过形式化验证的实现。

## 特性

- **增量维护**：插入只传播新变为真的元组；删除用 DRed 只重新检查受影响的候选，不重新物化全部规则。
- **按列索引与连接排序**（0.3）：闭包中每个关系为每一列维护哈希索引；连接时优先展开候选行最少的原子，任一原子无候选立即失败。
- **类型化 API 与查询**：`Database::new / update / snapshot`，以及 0.3 新增的 `query / contains / is_input / predicates`。
- **原子批量更新**：增删批次基于旧 EDB 校验，非法批次不改变数据库。
- **确定性 JSON 输出**：严格的输入校验；快照包含所有已声明谓词，行唯一且按 Unicode 标量值排序。
- **可验证**：随机差分测试 + 独立 Python 全量重算预言机 + CI。

## 安装

```sh
moon add icyaaaww/moondelta
```

在使用方软件包的 `moon.pkg` 中导入：

```moonbit
import {
  "icyaaaww/moondelta" @moondelta,
}
```

目标平台为 Wasm-GC。引擎仅依赖 MoonBit core；`moonbitlang/x@0.5.5` 只供附带的 CLI 做文件访问和进程退出。

## 快速上手

```moonbit
fn example() -> Json raise {
  // reach(x, y) :- edge(x, y).
  // reach(x, z) :- edge(x, y), reach(y, z).
  let rules : ReadOnlyArray[@moondelta.Rule] = [
    {
      head: { predicate: "reach", terms: ["$x", "$y"] },
      body: [{ predicate: "edge", terms: ["$x", "$y"] }],
    },
    {
      head: { predicate: "reach", terms: ["$x", "$z"] },
      body: [
        { predicate: "edge", terms: ["$x", "$y"] },
        { predicate: "reach", terms: ["$y", "$z"] },
      ],
    },
  ]
  let ab : @moondelta.Fact = { predicate: "edge", values: ["a", "b"] }
  let bc : @moondelta.Fact = { predicate: "edge", values: ["b", "c"] }
  let db = @moondelta.Database::new(rules, [ab, bc])

  // 从 a 出发能到达哪些点？ => [["a", "b"], ["a", "c"]]
  let _from_a = db.query({ predicate: "reach", terms: ["a", "$y"] })

  // 增量删除一条边：reach(a, c) 失去唯一推导路径而被撤回
  db.update(add=[], remove=[bc])
  let _gone = db.contains({ predicate: "reach", values: ["a", "c"] }) // false

  db.snapshot() // {"edge":[["a","b"]],"reach":[["a","b"]]}
}
```

## API 一览

| API | 说明 |
| --- | --- |
| `Atom` / `Rule` / `Fact` | 规则原子、规则、输入事实；使用只读数组。以 `$` 开头的项为变量。 |
| `Database::new(rules, facts)` | 校验规则（安全性、元数）并物化最小闭包。 |
| `db.update(add~, remove~)` | 应用一个原子批次；非法时抛出 `InputError` 且数据库保持不变。 |
| `db.snapshot()` | 返回当前全部关系的 JSON 快照（新值，不受后续修改影响）。 |
| `db.query(pattern)` | 按模式查询当前闭包，支持常量、变量和重复变量；结果唯一且已排序；未知谓词或元数不符时抛出 `InputError`。 |
| `db.contains(fact)` | 事实当前是否为真（显式输入或推导得到）。 |
| `db.is_input(fact)` | 事实当前是否为显式输入（EDB）。 |
| `db.predicates()` | 已声明谓词的有序列表。 |
| `run_json(input)` | 处理整条 JSON 轨迹的一站式入口。 |

## CLI 与 JSON 轨迹

仓库附带一个 CLI 示例（不承诺提供单独安装的二进制文件），读取一条 JSON 轨迹，并在初始化及每次更新后输出完整关系快照：

```sh
moon run cmd/moondelta -- examples/diamond.json
```

输入：

```json
{"version":1,"rules":[{"head":["reach","$x","$y"],"body":[["edge","$x","$y"]]}],"facts":[["edge","a","b"]],"updates":[{"label":"remove","add":[],"remove":[["edge","a","b"]]}]}
```

输出：

```json
{"version":1,"steps":[{"label":"initial","relations":{"edge":[["a","b"]],"reach":[["a","b"]]}},{"label":"remove","relations":{"edge":[],"reach":[]}}],"final":{"edge":[],"reach":[]}}
```

格式约定：

- 原子是由字符串组成的非空数组：一个非空谓词名称，后接零个或多个参数。每个谓词在整条轨迹中必须保持相同元数。规则参数中以 `$` 开头的字符串是变量，其他均为常量；事实中不得包含变量。重复变量约束取值相等。头部中的每个变量都必须出现在体部中；体部可以为空，但此时头部必须不含变量。
- `facts` 是显式输入（EDB），与推导闭包相互独立。更新根据**旧 EDB** 检查两个操作列表：删除不存在或仅由推导得到的事实、添加已存在的输入事实、初始事实重复、重复操作以及两个列表交叉重叠，都会报错。已有的仅推导事实可以获得显式支持。
- 所有示例中的字段都是必需字段。未知字段、重复对象键、错误的 JSON 类型、元数不一致以及不安全规则都会被拒绝。更新标签是字符串，不要求唯一。无效输入会产生诊断信息并以非零状态退出，不输出部分轨迹。
- 输入中任何位置声明的谓词都会出现在每个快照中。空关系表示为 `[]`，零元关系为真时表示为 `[[]]`。行唯一，并按 Unicode 标量值的字典序排序；谓词键同理。
- 不支持否定、算术、聚合、函数构造或规则变更。

`examples/diamond.json` 中，第一次删除移除一条通往 `d` 的路径，另一条路径仍能支持它；下一次删除切断进入 `d`/`e` 循环的最后一条路径——循环内部的结构可达性仍在，但从外部种子出发的存活性不再存在。

## 维护算法

**插入（半朴素）**：前沿只包含新变为真的元组。每个元组驱动按其谓词索引的规则位置，其余体部原子与当前闭包连接：每一层利用常量和已绑定变量查询列索引，选出候选行最少的原子优先展开；任一剩余原子没有候选行时整个连接立即失败。新头部去重后成为下一轮前沿，直到不再产生新元组。没有变量且体部为空的规则为初始前沿提供种子。

**删除（DRed）**：先从 EDB 撤销批次中的所有删除项，再基于**旧**闭包传播潜在丢失；仍有显式支持的元组构成支持边界。将整个候选集从闭包中移除，然后仅针对候选头部检查是否仍存在满足规则的见证（头部变量已绑定为候选元组），重新插入有见证的种子，并传播仅限于候选集的前沿。因此替代路径可以恢复元组，但循环不能充当自己的起始见证。最后针对恢复后的闭包处理所有添加项。

## 测试、验证与性能

```sh
moon check --target wasm-gc
moon test --target wasm-gc          # 单元测试 + 随机差分测试
python tools/verify.py              # CLI 输出与独立预言机逐步比对
python tools/bench.py               # 固定工作负载计时
```

- **随机差分测试**：`moon test` 生成 300 个随机程序（递归、常量、重复变量、零元谓词、EDB/IDB 重叠），每个执行 8 次随机增删批次，每一步都与测试内独立的朴素求值器比对，并交叉检查 `query` 与 `snapshot`。
- **独立预言机**：`tools/oracle.py` 每一步都从当前 EDB 全量重算最小不动点；`tools/verify.py` 用它检查附带轨迹（或 `--input PATH` 指定的轨迹）。这是有效的差分检查，不是形式化证明。
- **性能**：`tools/bench.py` 按 [验收文档](docs/ACCEPTANCE.md) 中的协议计时（release 构建、不计编译、预热、median/p95）。在记录的传递闭包工作负载上，0.3.0 相比 0.2.2：120 节点 2.56 s → 0.30 s，250 节点 34.9 s → 1.28 s。这是单机、单一工作负载形态的测量，不构成通用吞吐量承诺。

只有预言机、验证器和基准脚本需要 Python 3.10+，CLI 与库本身不需要。开发工具链为 `moon 0.1.20261016`、`moonc v0.10.16`。

## 限制

本实现面向检查和规模较小的有限输入。连接只使用单列索引和贪心顺序，没有多列复合索引、基于代价的连接优化器、持久化、线程间事务隔离或资源配额。递归闭包和候选集可能扩展到接近整个数据库；宽连接可能枚举大量见证；深层嵌套规则体会使用调用栈；CLI 输出所有快照所需的内存与快照总大小成正比。

## 项目结构

```text
engine.mbt                 引擎：数据模型、索引、半朴素插入、DRed 删除
trace.mbt                  JSON 轨迹解析、快照与查询 API
engine_wbtest.mbt          单元测试
differential_wbtest.mbt    随机差分测试
cmd/moondelta/             CLI 示例
examples/                  示例与回归轨迹
tools/                     oracle.py / verify.py / bench.py
docs/ACCEPTANCE.md         验收、验证方法与基准记录
```

版本历史见 [CHANGELOG](CHANGELOG.md)。[CI 工作流](.github/workflows/ci.yml) 在每次推送时运行检查、构建、测试、CLI 示例与差分验证。

## 许可证

MIT。完整声明见 [LICENSE](LICENSE)。MoonBit 工具链及其依赖各自遵循其自身许可证。
