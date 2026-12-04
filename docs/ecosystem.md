# FITS 生态对照与申报边界

2026 年 12 月 4 日在 GitHub MoonBit 仓库与 Mooncakes 文档中复查 FITS、fitsio、BITPIX、BINTABLE 和 WCS。最接近的公开项目是 `cosettese/MoonAstroFITS`。对照以其 `b84398f` 提交为准，核对了公开 API、README、源码树和文件预检入口。 [MoonAstroFITS README](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/README.md) [公开 API](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/pkg.generated.mbti)

| 能力 | MoonAstroFITS 已公开的接口和示例 | MoonFITS 的交付与验收 |
| --- | --- | --- |
| FITS 头、HDU、图像解码 | `parse_fits(Bytes)`、`decode_integer_image`、`decode_floating_image` | 共有的格式能力。MoonFITS 的 `range_source` 提供 64 位字节区间，在扫描头区时跳过数据区。 |
| 二进制表及 P/Q 堆 | `parse_binary_table`、`decode_binary_row`、P/Q 读写和 NASA 样本预检 | 共有的格式能力。MoonFITS 的 `read_column` 只取指定行列与必要堆区，测试按字节检查网络传输。 |
| FITS 写入 | 头卡、图像、扩展和二进制表编码 | MoonFITS 输出查询产生的独立 FITS 子图，复制裁剪区原始像素，保留缩放和单位，并平移天球参考像素 `CRPIX`。 |
| HTTP 固定快照 | Node.js 预检读取本地完整文件，再交给 `parse_fits(Bytes)` | `range_source.mjs` 和 HTTP worker 直接发出范围请求，校验强 `ETag`、`If-Match`、`Content-Range` 和响应体。 |
| 天球坐标到科学图像 | 对照版本的接口与示例未列 WCS 变换或天区裁剪 | `celestial_wcs` 和 `sky_cutout` 完成五种投影正反变换、裁边和读取，Astropy/WCSLIB 验证具体像素。 |
| ASCII 表和完整性验证 | 公共 API 主要提供二进制表与结构校验 | MoonFITS 另有 `TABLE` 字段读取及 `DATASUM/CHECKSUM` 校验，作为归档查询的配套。 |

MoonAstroFITS 的本地预检使用 `readFileSync`，其公开 API 返回完整像素数组或指定行。MoonFITS 的端到端用例从同一 URL 依次读取头区和选中范围，在对象变化时使整个查询失败。 [对照项目的预检入口](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/cmd/preflight-js/main.mbt) [MoonFITS HTTP 范围实现](../tools/http_range_worker.mjs) [查询源码](../cutout.mbt)

成熟工具 Astropy 已经通过 `fsspec`、`ImageHDU.section`、`Cutout2D` 与 WCSLIB 提供同类工作流。它用于生成独立测试数据和给出期望值。MoonFITS 的用途是让 MoonBit 应用直接调用这些归档查询基础能力，用 Wasm 和字节 I/O 宿主完成部署。项目依据公开 FITS、WCS 与 HTTP 标准独立实现，并保留 MIT 许可。 [Astropy 云端子集文档](https://docs.astropy.org/en/stable/io/fits/usage/cloud.html) [FITS WCS](https://science.data.nasa.gov/fits/documentation/wcs)

## 评审复现

| 验收项 | 命令与可观测结果 |
| --- | --- |
| 远程天区裁剪 | `python tools/remote_interop.py` 从 2,102,400 字节的 FITS 通过 7 个 GET 获取 2,976 字节，返回 Astropy 期望的全部 48 个像素。 |
| 公开云存储 | `python tools/remote_interop.py --public-hst` 通过 HTTPS 从公开的 HST 归档裁出 4×3 天区窗口。51 个 GET 共传输 138,288 字节，全文件长 224,202,240 字节。12 个像素与 Astropy 远程读取一致。 |
| 列投影 | 同一脚本从 6 个 HDU 的测试文件请求 Q 列的一行。扫描头区后，数据读取为 16 字节描述符与两项各 8 字节的浮点值。 |
| 子图交付 | 同一脚本将远程图像窗口保存为独立 FITS。Astropy 验证文件结构、原始像素、物理缩放、空值与裁剪后的天球坐标。 |
| 快照错误 | 同一脚本检查 7 种不合约响应，包括拒绝 `200` 退回完整下载、`412`、同长度但 ETag 变化、弱 ETag 和短响应。 |
| 坐标误差 | 对比 WCSLIB 的 `all_pix2world`，并将同一位置反投影到原像素。覆盖轴交换、`PC+CDELT`、`CROTA2`、角度单位和 `LONPOLE`。 |
| 格式配套 | `python tools/interop.py` 对照图像、ASCII 表、二进制表和校验和。可加 NASA NICMOS 与 IUE 样本参数。 |

天区裁剪支持二维无畸变的 `TAN`、正交 `SIN`、`ARC`、`STG`、`ZEA`，坐标系由 FITS 头确定。SIP、带投影参数的变体、坐标系之间的转换和压缩 HDU 的类型化解码属于扩展范围。远程传输要求源站支持单段字节区间和强 `ETag`。本地 HTTP 和公开 HTTPS 两类验证均按响应体字节数计量。

WCS 将相对于 `CRPIX` 的像素差乘以线性矩阵，再用 `LONPOLE` 将投影平面旋转到局部东、北方向。五种投影各自定义平面半径与球面角距的关系。反变换先求天球目标在参考方向上的分量，再求平面半径并用逆矩阵得到像素位置。奇异矩阵、投影域外坐标和带未实现畸变约定的头区会返回明确的错误。 [WCS Paper II](https://arxiv.org/abs/astro-ph/0207413) [坐标变换源码](../wcs.mbt)
