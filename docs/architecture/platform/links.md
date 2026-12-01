# 路由链接合同

## 目的

共享 Core Link 使用 TanStack Router 的 location、navigate 和 preload 能力。每个宿主拥有自己的路由树。[Link 实现](../../../frontend/core/platform/Link.tsx) · [导航用例](../../../frontend/core/platform/Link.test.tsx)

## 链接合同

Core uses `frontend/core/platform/Link.tsx`:

```tsx
<PlatformLink
  route={dsbRoutes.section({ community, section: 'appearance' })}
  navigation='router'
  preserveSearch
>
  Appearance
</PlatformLink>
```

该合同接受以下任一种形式：

- `route`：内部的类型化 Dashboard 路由目标；
- `href`：普通 URL，包括外部 URL。

`PlatformLink` 始终渲染原生 `<a>`。显式使用 `navigation="router"` 时，未指定 target 且无修饰键的主键点击使用客户端导航；
外链、新标签页和带修饰键点击继续使用浏览器原生行为。

## Host 实现

### TanStack hosts

宿主安装自己的 TanStack Router，跨应用 href 使用整页导航。站内 route 由 Core 的 [route 解析器](../../../frontend/core/platform/route.ts) 生成。

## 语义边界

导航使用链接：

```tsx
<PlatformLink route={target}>Settings</PlatformLink>
```

动作使用按钮：

```tsx
<button type='button' onClick={onCollapse}>
  Collapse
</button>
```

导航项不得实现为调用 `navi.to()` 的按钮。使用真正的链接可以保留键盘导航、复制链接、
在新标签页打开、修改键点击、浏览器回退和辅助技术语义。

`navi.to()` 仍适合重定向、提交后的跳转以及前进/后退等命令式导航。

## Search 参数

Dashboard 路由构造器返回与运行时无关的 `TRouteTarget`。请求 `preserveSearch` 时，Core
使用当前 search 状态解析它：

```text
Core route target
  -> /community/dash/...
```

旧 `dashboard` 根片段已经删除，不提供兼容解析。

## 添加新平台

新宿主接入共享链接时，确认应用内路由、跨应用 URL、修饰键点击和预加载行为。[路径测试](../../../frontend/core/platform/route.test.ts)
