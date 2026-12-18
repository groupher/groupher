defmodule GroupherServerWeb.CredentialGraphQL do
  @moduledoc """
  API / MCP bearer route -> CredentialGraphQL -> Absinthe.Plug -> schema

  Executes credential requests without Absinthe's debug dump of the document and variables.
  Phoenix's route parameter log is disabled on these two routes. Request IDs and
  audit errors still use the normal request logger.
  """
  defdelegate init(opts), to: Absinthe.Plug

  def call(conn, opts) do
    previous = Logger.get_process_level(self())

    if previous in [nil, :all, :debug] do
      Logger.put_process_level(self(), :info)

      try do
        Absinthe.Plug.call(conn, opts)
      after
        case previous do
          nil -> Logger.delete_process_level(self())
          level -> Logger.put_process_level(self(), level)
        end
      end
    else
      Absinthe.Plug.call(conn, opts)
    end
  end
end
