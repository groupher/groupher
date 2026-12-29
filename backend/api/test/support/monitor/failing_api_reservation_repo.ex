defmodule GroupherServer.Test.FailingApiReservationRepo do
  @moduledoc false
  def insert_all(_, _, _) do
    raise DBConnection.ConnectionError, message: "controlled reservation failure"
  end
end
