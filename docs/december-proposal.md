# 2026 年 12 月 MoonBit 黑客松申报书

**申报人** 顿文爽（`DWS-ai-nb`）　｜　**项目许可** MIT

## 1. 项目名称

**MoonFITS · FITS 观测归档远程查询与天区裁剪**

## 2. 项目简介

MoonFITS 是面向 MoonBit/Wasm 的科学数据查询库。输入 FITS 文件或 HTTP(S) URL，可按天球坐标提取图像窗口，按行列提取星表与光谱数据，并导出可由其他 FITS 工具读取的子图。查询过程按字节区间读取，记录实际传输量。

## 3. 项目方向与通用性

方向为科学数据基础库与云归档访问。本地文件、内存和远程对象共用 FITS 核心，适用于不同望远镜数据、科学数据立方体、星表和光谱表。覆盖标准图像与两类表扩展，天区查询支持五种二维无畸变投影。 [FITS 4.0](https://fits.gsfc.nasa.gov/standard40/fits_standard40aa-le.pdf) · [FITS WCS](https://science.data.nasa.gov/fits/documentation/wcs)

`MoonAstroFITS` 已提供 FITS 头卡、HDU、像素和二进制表（含 P/Q）的解析及通用写入，其读取 API 接收完整字节。MoonFITS 的交付重点是**固定版本的远程字节查询、天球坐标裁剪、按列取堆区和带坐标的子图导出**。Astropy 已有成熟远程子集工作流，本项目把这些基础能力带入仅部署 MoonBit/Wasm 与字节 I/O 宿主的应用。 [生态逐项对照](https://github.com/DWS-ai-nb/moonfits/blob/main/docs/ecosystem.md)

## 4. 三个完整使用场景

| 场景 | 输入、操作与预期结果 |
| --- | --- |
| 云端档案预览 | 档案浏览器传入 FITS URL、图层编号、目标经纬度和窗口尺寸。用 `sky` 返回窗口坐标、像素和传输统计。在公开 HST 归档中，4×3 窗口的 12 个像素与 Astropy 逐值一致，51 次 GET 共读取 **138,288 / 224,202,240 字节**。 |
| 选取观测光谱 | 分析人员指定星表 HDU、行范围和光谱列名，以 `column` 得到包含空行的变长光谱向量。对照用例在读完头区后，仅请求 16 字节 Q 描述符和两项共 16 字节的观测值。 |
| 共享校准子图 | 研究者用 `export-sky` 从本地或云端观测帧生成小 FITS 文件，交给采用其他工具的同伴。导出保留原始像素、缩放、空值及单位，并平移 `CRPIX`。Astropy 复开后校验数据与天球坐标。 |

## 5. 核心功能与验收

- **远程范围读取。** 从 HTTP `206` 获取文件长和强 `ETag`，后续用 `If-Match` 固定版本。精确核对区间、总长和响应体。可选择有上限的头区预读，减少往返。 [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110.html)
- **数据查询与子图输出。** 解析 `CD` 或 `PC+CDELT` 矩阵、旋转和参考轴，完成 `TAN/SIN/ARC/STG/ZEA` 正反变换。支持多 HDU、图像窗口、ASCII 表、二进制定长及变长列、FITS 校验和和子图导出。压缩扩展和随机组保留定位与原始区间访问。
- **实测与演示。** 公开代码版本已在干净的 Windows 目录重建，JS、Wasm、Wasm GC 各通过 10 个单元测试。Linux CI 也已通过。按 README 构建后，运行 `python examples/run_cases.py` 复现三个场景，运行 `python tools/remote_interop.py` 对照 Astropy/WCSLIB 并检查传输量、版本变化和错误响应。 [复现命令](https://github.com/DWS-ai-nb/moonfits#复现测试) · [CI 结果](https://github.com/DWS-ai-nb/moonfits/actions/runs/47264892473)

## 6. 项目类型

**原创项目。** MoonBit 核心依据公开 FITS、WCS 与 HTTP 标准独立实现，开发、测试和材料整理使用 AI 辅助。评审可通过演示复核远程版本校验、字节偏移计算和裁剪后的 `CRPIX` 平移。 [十二月赛验收规则](https://moonbitlang.github.io/Hackathon2026/)

## 7. 参考项目、来源与许可

Astropy 7.2.0（BSD-3-Clause）用于生成样本、验收坐标和读取结果。MoonAstroFITS（Apache-2.0）用于公开生态对照。MoonFITS 源码采用 MIT。 [Astropy 源码与许可](https://github.com/astropy/astropy/blob/v7.2.0/LICENSE.rst) · [MoonAstroFITS 源码](https://github.com/cosettese/MoonAstroFITS/tree/b84398fe6e5238a264536ccf04e5e021b69645c7) · [对照项目许可](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/LICENSE)

## 8. GitHub 仓库与提交记录

代码已推送至 `DWS-ai-nb/moonfits` 的公开 `main`。已实测的代码版本 `09cb50b` 含 **13 个提交**，其中 **10 个涉及源码、测试或可运行示例**。记录覆盖 FITS 读取、WCS、远程查询、独立验证、子图导出和三场景演示。正式验收按赛事通知提交代码、README、测试与复现说明。 [公开仓库](https://github.com/DWS-ai-nb/moonfits) · [代码版本](https://github.com/DWS-ai-nb/moonfits/tree/09cb50bd2992b4468fcc1b6235ee8b63d1cc7d47) · [提交历史](https://github.com/DWS-ai-nb/moonfits/commits/main/)
