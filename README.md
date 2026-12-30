# ProjectMT3

## 侧塔 1 层的密室群入口预留

两座侧塔各留出一间 2×2 的空房，唯一入口由一个 `BP_Enemy_ZHANWEI` 挡住。房内暂不放置道具、传送阵或事件。坐标从地图左上角 `(0, 0)` 起算，向右为 x 正方向，向下为 y 正方向。

| 路线 | 空房范围（含边界） | 门口守卫 | 后续接入 |
| --- | --- | --- | --- |
| [勇士侧塔 1 层](Data/Maps/BMTS_001.json) | 右下角 `(9, 9)` 至 `(10, 10)` | `(9, 8)` | [勇士密室群](Data/Maps/BSecret/_world.json) |
| [公主侧塔 1 层](Data/Maps/PMTS_001.json) | 左上角 `(0, 0)` 至 `(1, 1)` | `(1, 2)` | [公主密室群](Data/Maps/PSecret/_world.json) |

后续开放入口时，可按地图标签定位这两个守卫。勇士侧为 `Enemies_BP_Enemy_ZHANWEI_default_9_8`，公主侧为 `Enemies_BP_Enemy_ZHANWEI_default_1_2`。同层原有的挡路怪和其他楼层的占位均独立保留。
