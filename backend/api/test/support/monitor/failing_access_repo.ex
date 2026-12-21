defmodule GroupherServer.Test.FailingAccessRepo do
  @moduledoc false
  def insert(_, _), do: raise(DBConnection.ConnectionError, message: "controlled access failure")
end
