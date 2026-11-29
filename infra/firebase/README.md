# api.takt.pigdogie.com.au

Firebase Hosting 把 `api.takt.pigdogie.com.au` 的所有请求转发到 Cloud Run 上的 `takt-api`（australia-southeast1）。Cloud Run 自带的域名映射不支持 Sydney 区域，所以用这种方式绑定域名。

```sh
cd infra/firebase
npx firebase-tools deploy --only hosting   # 只有改了这个目录才需要重新部署；后端更新不用
```

限制：
- 每个请求最长 60 秒。笔记整理（`POST /notes/:id/extract`）会同步调用 LLM，长笔记可能超时。上线这个功能之前，要么改成异步，要么换成全球负载均衡器 + serverless NEG。
- 除 `__session` 以外的 cookie 会被去掉（API 不用 cookie）。
- 响应如果带 `Cache-Control: public`，会被 CDN 缓存。API 不要对用户数据返回这个头。
