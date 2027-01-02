defmodule GroupherServer.Test.Query.Accounts.Mailbox do
  @moduledoc false

  use GroupherServer.TestMate

  @profile """
  query ProfileMailbox($login: String!) {
    user(login: $login) {
      mailbox { isEmpty unreadTotalCount unreadMentionsCount unreadNotificationsCount }
    }
  }
  """

  test "本人默认启用，拒绝后重放原回执，其他账号独立" do
    {:ok, user} = db_insert(:user)
    {:ok, other} = db_insert(:user)
    conn = simu_conn(:user, user)
    query = "query { directPreferences { enabled generation } }"

    mutation = """
    mutation UpdateDirectPreferences($commandId: ID!) {
      updateDirectPreferences(commandId: $commandId, enabled: false, generation: 0) {
        enabled generation
      }
    }
    """

    default = %{"enabled" => true, "generation" => 0}
    assert ^default = sample("read", fn -> gq_query(conn, query) end)
    vars = %{commandId: Ecto.UUID.generate()}
    denied = %{"enabled" => false, "generation" => 1}
    assert ^denied = sample("write", fn -> gq_mutation(conn, mutation, vars) end)
    assert ^denied = sample("replay", fn -> gq_mutation(conn, mutation, vars) end)
    assert ^denied = gq_query(conn, query)
    assert ^default = gq_query(simu_conn(:user, other), query)
  end

  defp sample(operation, run) do
    alias GroupherServer.Performance
    alias Performance.SqlCapture
    {result, sample} = SqlCapture.capture("direct-preferences", operation, run)

    IO.inspect({operation, SqlCapture.counts(sample.queries), sample.elapsedUs},
      label: "Direct preferences SQL"
    )

    result
  end

  test "batch_update_status returns error when any user update fails" do
    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             Accounts.Mailbox.batch_update_status([-1])
  end

  test "新收件人的两类未读摘要均为空" do
    {:ok, user} = db_insert(:user)

    assert %{
             "mailbox" => %{
               "isEmpty" => true,
               "unreadTotalCount" => 0,
               "unreadMentionsCount" => 0,
               "unreadNotificationsCount" => 0
             }
           } = gq_query(simu_conn(:user, user), @profile, %{login: user.login})
  end
end
