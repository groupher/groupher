defmodule GroupherServerWeb.CredentialGraphQL do
  @moduledoc """
  GraphQL bearer route -> CredentialGraphQL -> Absinthe.Plug -> schema

  Executes credential requests without Absinthe's debug dump of the document and variables.
  Phoenix's route parameter log is disabled on these routes. Request IDs and
  audit errors still use the normal request logger.
  """
  defdelegate init(opts), to: Absinthe.Plug

  def call(conn, opts) do
    previous = Logger.get_process_level(self())
    if previous in [nil, :all, :debug], do: Logger.put_process_level(self(), :info)

    try do
      GroupherServer.CommandPipeline.Outcome.observe(fn -> Absinthe.Plug.call(conn, opts) end)
    rescue
      error ->
        conn = GroupherServerWeb.ApiTokenContext.exception_conn(conn)
        Plug.Conn.WrapperError.reraise(conn, :error, error, __STACKTRACE__)
    catch
      type, reason ->
        conn = GroupherServerWeb.ApiTokenContext.exception_conn(conn)

        Plug.Conn.WrapperError.reraise(%Plug.Conn.WrapperError{
          conn: conn,
          kind: type,
          reason: reason,
          stack: __STACKTRACE__
        })
    after
      case previous do
        nil -> Logger.delete_process_level(self())
        level -> Logger.put_process_level(self(), level)
      end
    end
  end
end
