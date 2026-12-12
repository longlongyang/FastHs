# FastHs 中文站点

`site/` 里的 HTML、CSS、JavaScript 和 SVG 可以直接部署到静态服务器的子目录。浏览器通过 HTTP 加载 SVG 图标，请从仓库根目录启动预览服务，打开 <http://127.0.0.1:8713/>。

```sh
python3 -m http.server 8713 --bind 127.0.0.1 --directory site
```

首页是 `site/index.html`。更新性能数据时，同步检查 `docs/KUDA.zh-CN.md`、首页和 `site/site.js` 中的矩阵乘法耗时。

两篇教程分别来自 `docs/LLM_FROM_SCRATCH.zh-CN.md` 和 `docs/QWEN_LORA.zh-CN.md`。修改原文或 `tools/guide.html` 后，在仓库根目录重新生成并提交两份 HTML。渲染器需要 Python 3.9 或更高版本。

```sh
python3 -m venv build/env-site
build/env-site/bin/python -m pip install markdown-it-py==3.0.0 Pygments==2.17.2
build/env-site/bin/python tools/render_guides.py
build/env-site/bin/python tools/render_guides.py --check
```

渲染器会把示例源码链接指向 GitHub 上的 `main` 分支。发布后可以从[站点首页](https://typed.cn/fasths/)进入两篇教程，检查目录、代码复制和跨页跳转。
