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

  test "update_status_many returns error when any user update fails" do
    assert {:error, %ErrorCat.Error{reason: :not_exist}} =
             Accounts.Mailbox.update_status_many([-1])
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
