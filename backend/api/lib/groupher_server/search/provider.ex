defmodule GroupherServer.Search.Provider do
  @moduledoc """
  领域根门面声明资源并批量发现授权组合。分页与候选确认共用 search/3。

      静态声明 -> 批量能力 -> 单分支分页、建议或候选确认
  """

  alias GroupherServer.{Pagi, Search}
  alias Helper.ORM.Pagi.Page

  @callback search_resources() :: [map()]
  @callback search_capabilities(Search.Ctx.t()) :: {:ok, map()} | {:error, term()}
  @callback search(map(), Search.Ctx.t(), Pagi.Params.t() | nil) ::
              {:ok, Page.t()} | {:error, term()}
  @callback search(map(), Search.Ctx.t(), [map()]) :: {:ok, [map()]} | {:error, term()}
  @callback suggest(map(), Search.Ctx.t()) :: {:ok, [map()]} | {:error, term()}
  @callback audit_denied(Search.Ctx.t(), term()) :: {:ok, term()} | {:error, term()}
  @callback scan_keys(map(), Search.Ctx.t()) :: {:ok, list()} | {:error, term()}
  @callback documents(list(), Search.Ctx.t()) :: {:ok, list()} | {:error, term()}

  @optional_callbacks suggest: 2, audit_denied: 2, scan_keys: 2, documents: 2
end
