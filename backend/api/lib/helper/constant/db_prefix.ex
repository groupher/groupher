defmodule Helper.Constant.DBPrefix do
  @moduledoc """
  Canonical PostgreSQL schema prefixes used by Ecto schemas and migrations.

  Keeping these names in one module prevents domain schemas from drifting onto
  differently named database namespaces.

  Business position:

      Domain or web caller
        -> DBPrefix
        -> normalized value / infrastructure
  """

  @default "public"
  @cms "cms"
  @accounts "accounts"
  @passport "passport"
  @monitor "monitor"
  @analysis "analysis"
  @delivery "delivery"
  @messaging "messaging"
  @search "search"
  @subs "subs"
  @log "log"
  @activity "activity"
  @alert_wall "alert_wall"
  @review_bot "review_bot"

  @doc "Returns the default PostgreSQL schema prefix."
  def default, do: @default
  @doc "Returns the CMS PostgreSQL schema prefix."
  def cms, do: @cms
  @doc "Returns the Messaging PostgreSQL schema prefix."
  def messaging, do: @messaging

  @doc "返回 Search 的 PostgreSQL schema 前缀。"
  def search, do: @search
  @doc "返回 Subs 的 PostgreSQL schema 前缀。"
  def subs, do: @subs

  @doc "Returns the Delivery PostgreSQL schema prefix."
  def delivery, do: @delivery
  @doc "Returns the Analysis PostgreSQL schema prefix."
  def analysis, do: @analysis
  @doc "Returns the Accounts PostgreSQL schema prefix."
  def accounts, do: @accounts
  @doc "Returns the Passport PostgreSQL schema prefix."
  def passport, do: @passport
  @doc "Returns the Monitor PostgreSQL schema prefix."
  def monitor, do: @monitor
  @doc "Returns the Log PostgreSQL schema prefix."
  def log, do: @log
  @doc "Returns the Activity PostgreSQL schema prefix."
  def activity, do: @activity
  @doc "Returns the AlertWall PostgreSQL schema prefix."
  def alert_wall, do: @alert_wall
  @doc "Returns the ReviewBot PostgreSQL schema prefix."
  def review_bot, do: @review_bot
end
