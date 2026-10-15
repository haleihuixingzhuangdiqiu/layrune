# Layrune

原生 macOS 设计管理工作台：组织 Figma 分区与子页面，关联 PRD、需求及版本，并准备 AI 开发资料。

当前为 Apple Silicon 内测版本。源码仓库保持私有，不包含真实设计缓存、用户凭据、运行数据库和本地回归资料。

- [Mac 应用与使用说明](outputs/FigmaWorkbench/README.md)
- [分版本验收与边界](outputs/FigmaWorkbench/VALIDATION.md)
- [官网源码](outputs/SigmanWebsite/README.md)
- [详细教程](outputs/Layrune-详细使用教程.html)
- [部署准备](outputs/LayruneDeployment/README.md)

## 本地验证

```sh
swift test --package-path outputs/FigmaWorkbench
zsh outputs/FigmaWorkbench/build-app.sh
python3 outputs/SigmanWebsite/scripts/build.py
python3 outputs/SigmanWebsite/scripts/check.py
```

构建输出位于被忽略的 `work/` 和安装 ZIP 中。运行配置只使用公开示例；Figma/AI/文档服务凭据通过本机钥匙串或部署环境配置，不提交到 Git。

官网的 Northstar 演示是原创合成资料；历史视频来源和验证范围见各项目的验收文档。公开发布、正式签名、公证和支付上线尚未完成。
