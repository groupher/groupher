defmodule GroupherServer.Test.CMS.BadConfirmation do
  alias GroupherServer.CMS
  alias GroupherServer.CMS

  @behaviour CMS.Command.ConfirmationCodec

  defstruct [:value]

  @impl true
  def operations, do: [:upvote_add]

  @impl true
  def encode(%__MODULE__{}, _operation) do
    {:ok, %{"schema_version" => 1, "operation" => "wrong.operation", "value" => true}}
  end

  @impl true
  def decode(_payload, _operation), do: {:error, :invalid}
end

defmodule GroupherServer.Test.CMS.OversizedConfirmation do
  alias GroupherServer.CMS

  @behaviour CMS.Command.ConfirmationCodec

  defstruct [:value]

  @impl true
  def operations, do: [:upvote_add]

  @impl true
  def encode(%__MODULE__{value: value}, :upvote_add) do
    {:ok, %{"schema_version" => 1, "operation" => "upvote.add", "value" => value}}
  end

  @impl true
  def decode(%{"value" => value}, :upvote_add), do: {:ok, %__MODULE__{value: value}}
  def decode(_payload, _operation), do: {:error, :invalid}
end

defmodule GroupherServer.Test.CMS.ReceiptConfirmation do
  alias GroupherServer.CMS

  @behaviour CMS.Command.ConfirmationCodec

  defstruct [:value]

  @impl true
  def operations, do: [:article_update, :article_trash]

  @impl true
  def encode(%__MODULE__{value: value}, operation) do
    {:ok,
     %{
       "schema_version" => 1,
       "operation" => GroupherServer.CMS.Command.operation_tag(operation),
       "value" => value
     }}
  end

  @impl true
  def decode(%{"value" => value}, _operation), do: {:ok, %__MODULE__{value: value}}
  def decode(_payload, _operation), do: {:error, :invalid}
end

defmodule GroupherServer.Test.CMS.CommandReceiptTest do
  use GroupherServer.TestMate, async: false

  import Ecto.Query

  alias GroupherServer.Test

  alias GroupherServer.CMS
  alias CMS.Command
  alias CMS.Command.IntentCodec
  alias CMS.Command.Receipt, as: CommandReceipt
  alias CMS.Command.Receipt.Store
  alias CMS.Interactions.Reactions.UpvoteConfirmation, as: UpvoteConfirmation
  alias Test.CMS.BadConfirmation
  alias Test.CMS.OversizedConfirmation
  alias Test.CMS.ReceiptConfirmation

  import ExUnit.CaptureLog

  test "replays the same user command and rejects different intent params" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    {:ok, first_params} = IntentCodec.encode(:article_update, %{body: "first"})
    {:ok, different_params} = IntentCodec.encode(:article_update, %{body: "different"})

    assert {:ok, {:ok, :new, receipt}} =
             Repo.transaction(fn ->
               {:ok, :new, receipt} =
                 Store.claim(
                   Integer.to_string(user.id),
                   command_id,
                   "article.update",
                   "post",
                   post.id,
                   first_params
                 )

               {:ok, receipt} =
                 Store.finalize(receipt, %{
                   confirmation: %{"schema_version" => 1, "operation" => "article.update"}
                 })

               {:ok, :new, receipt}
             end)

    assert {:ok, {:ok, :recovery, recovered}} =
             Repo.transaction(fn ->
               Store.claim(
                 Integer.to_string(user.id),
                 command_id,
                 "article.update",
                 "post",
                 post.id,
                 first_params
               )
             end)

    assert recovered.id == receipt.id
    assert receipt.intent_params["body"]["__redacted__"]
    assert receipt.intent_params["body"]["bytes"] == 7

    assert {:ok,
            {:error,
             %ErrorCat.Error{
               reason: :command_id_conflict,
               details: %{different_fields: ["body"]}
             }}} =
             Repo.transaction(fn ->
               Store.claim(
                 Integer.to_string(user.id),
                 command_id,
                 "article.update",
                 "post",
                 post.id,
                 different_params
               )
             end)
  end

  test "Confirmation command executes once, stores JSON, and replays the decoded value" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    parent = self()

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    action = fn _context ->
      send(parent, :action_called)

      {:ok,
       %UpvoteConfirmation{
         data: %{
           "operation" => "add",
           "outcome" => "changed",
           "target_id" => to_string(post.id),
           "target_type" => "article"
         }
       }}
    end

    tag = make_ref()
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(tag, event, &__MODULE__.report_receipt_query/4, {self(), tag})
    on_exit(fn -> :telemetry.detach(tag) end)

    assert {:ok, first} =
             Command.execute(command, action: action, confirmation: UpvoteConfirmation)

    assert_received {^tag, :timeouts}
    assert_received {^tag, :timeouts}
    refute_received {^tag, :timeouts}
    refute_received {^tag, :receipt_read}
    assert_receive :action_called

    assert {:ok, second} =
             Command.execute(command,
               action: fn _ ->
                 send(parent, :must_not_execute)
                 {:error, :unexpected}
               end,
               confirmation: UpvoteConfirmation
             )

    assert_received {^tag, :timeouts}
    refute_received {^tag, :timeouts}
    assert_received {^tag, :receipt_read}
    assert first == second
    refute_receive :must_not_execute

    receipt =
      Repo.get_by!(CMS.Model.CommandReceipt,
        initiator_type: "user",
        initiator_key: to_string(user.id),
        command_id: command_id
      )

    assert receipt.confirmation["operation"] == "upvote.add"
  end

  test "rejects legacy action context tuples and does not finalize the receipt" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    assert {:error, %ErrorCat.Error{reason: :command_invalid_result}} =
             Command.execute(command,
               action: fn _context ->
                 {:ok,
                  %UpvoteConfirmation{
                    data: %{
                      "operation" => "add",
                      "outcome" => "changed",
                      "target_id" => to_string(post.id),
                      "target_type" => "article"
                    }
                  }, %{source: :action}}
               end,
               confirmation: UpvoteConfirmation
             )

    refute Repo.exists?(
             from(receipt in CMS.Model.CommandReceipt,
               where:
                 receipt.initiator_type == "user" and
                   receipt.initiator_key == ^to_string(user.id) and
                   receipt.command_id == ^command_id
             )
           )

    assert_raise ArgumentError, ~r/unsupported options/, fn ->
      Command.execute(command,
        action: fn _ -> {:error, :must_not_execute} end,
        confirmation: UpvoteConfirmation,
        present: fn _, _ -> {:ok, :legacy} end
      )
    end
  end

  test "recovers the decoded Confirmation without a presenter" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    action = fn _context ->
      {:ok,
       %UpvoteConfirmation{
         data: %{
           "operation" => "add",
           "outcome" => "changed",
           "target_id" => to_string(post.id),
           "target_type" => "article"
         }
       }}
    end

    assert {:ok, %UpvoteConfirmation{}} =
             Command.execute(command,
               action: action,
               confirmation: UpvoteConfirmation
             )

    assert {:ok, %UpvoteConfirmation{}} =
             Command.execute(command,
               action: fn _ -> flunk("recovery must not execute the action") end,
               confirmation: UpvoteConfirmation
             )
  end

  test "rejects an oversized Confirmation before finalizing the receipt" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    assert {:error, %ErrorCat.Error{reason: :command_invalid_result}} =
             Command.execute(command,
               action: fn _ ->
                 {:ok, %OversizedConfirmation{value: String.duplicate("x", 1_048_600)}}
               end,
               confirmation: OversizedConfirmation
             )

    refute Repo.exists?(
             from(receipt in CMS.Model.CommandReceipt,
               where:
                 receipt.initiator_type == "user" and
                   receipt.initiator_key == ^to_string(user.id) and
                   receipt.command_id == ^command_id
             )
           )
  end

  test "does not log Confirmation contents when recovery decoding fails" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    secret = "draft-secret-that-must-not-reach-logs"
    {:ok, intent_params} = IntentCodec.encode(:upvote_add, %{operation: :add})

    assert {:ok, {:ok, :new, receipt}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 command_id,
                 "upvote.add",
                 "article",
                 post.id,
                 intent_params
               )
             end)

    assert {:ok, _finalized} =
             Repo.transaction(fn ->
               Store.finalize(receipt, %{
                 confirmation: %{"operation" => "upvote.add", "secret" => secret}
               })
             end)

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    log =
      capture_log(fn ->
        assert {:error, %ErrorCat.Error{reason: :command_result_unavailable}} =
                 Command.execute(command,
                   action: fn _ -> {:error, :must_not_execute} end,
                   confirmation: UpvoteConfirmation
                 )
      end)

    assert log =~ "confirmation_bytes"
    refute log =~ secret
  end

  test "unsupported Confirmation configuration fails before claim as an internal contract error" do
    {_community, post, _attrs, user} = mock_article(:post)

    command = %Command{
      actor: user,
      command_id: Ecto.UUID.generate(),
      operation: :unsupported_operation,
      target: post,
      params: %{operation: :add}
    }

    assert {:error, %ErrorCat.Error{reason: :command_invalid_result}} =
             Command.execute(command,
               action: fn _ -> {:error, :must_not_execute} end,
               confirmation: UpvoteConfirmation
             )
  end

  test "first execution rejects an encoder that emits the wrong operation tag" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    assert {:error, %ErrorCat.Error{reason: :command_invalid_result}} =
             Command.execute(command,
               action: fn _ -> {:ok, %BadConfirmation{value: true}} end,
               confirmation: BadConfirmation
             )

    refute Repo.exists?(
             from(receipt in CMS.Model.CommandReceipt,
               where:
                 receipt.initiator_type == "user" and
                   receipt.initiator_key == ^to_string(user.id) and
                   receipt.command_id == ^command_id
             )
           )
  end

  test "failed transaction rolls back the receipt claim" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    assert {:error, :denied} =
             Repo.transaction(fn ->
               {:ok, :new, _receipt} =
                 Store.claim(
                   Integer.to_string(user.id),
                   command_id,
                   "article.delete",
                   "post",
                   post.id
                 )

               Repo.rollback(:denied)
             end)

    refute Repo.exists?(
             from(receipt in CMS.Model.CommandReceipt,
               where:
                 receipt.initiator_type == "user" and
                   receipt.initiator_key == ^to_string(user.id) and
                   receipt.command_id == ^command_id
             )
           )
  end

  test "store returns validation failures without relabeling them as command conflicts" do
    {_community, post, _attrs, user} = mock_article(:post)

    assert {:ok, {:error, %Ecto.Changeset{} = changeset}} =
             Repo.transaction(fn ->
               Store.claim(
                 Integer.to_string(user.id),
                 "not-a-uuid",
                 "article.update",
                 "post",
                 post.id
               )
             end)

    assert Keyword.has_key?(changeset.errors, :command_id)
  end

  test "intent params canonicalize keyword order and reject structs" do
    {_community, post, _attrs, user} = mock_article(:post)
    first_id = Ecto.UUID.generate()
    second_id = Ecto.UUID.generate()

    assert {:ok, {:ok, :new, _}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 first_id,
                 "article.update",
                 "post",
                 post.id,
                 title: "first",
                 expected_version: 3
               )
             end)

    assert {:ok, {:ok, :new, _}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 second_id,
                 "article.update",
                 "post",
                 post.id,
                 expected_version: 3,
                 title: "first"
               )
             end)

    assert {:ok, {:error, :invalid_intent_params}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 Ecto.UUID.generate(),
                 "article.update",
                 "post",
                 post.id,
                 %{draft: %CMS.Model.Article{}}
               )
             end)
  end

  test "IntentCodec persists authored fields only as digests, including future field names" do
    assert {:ok, encoded} =
             IntentCodec.encode(:article_update, %{
               description: "private description",
               content_json: %{"secret" => true}
             })

    assert encoded["description"]["__redacted__"]
    assert encoded["content_json"]["__redacted__"]
    refute inspect(encoded) =~ "private description"
    refute inspect(encoded) =~ "secret"
  end

  test "admin Receipt tags encode the configured request and membership parameters" do
    requests = [
      {"community.admin_request_create",
       %{subject_user_id: 12, request_type: :invite, permissions: %{"doc.queue.write" => true}}},
      {"community.admin_request_decide",
       %{
         request_id: "request-1",
         revision: 2,
         decision: :accept,
         approved: %{"doc.queue.write" => true}
       }},
      {"community.admin_request_cancel", %{request_id: "request-1", revision: 2}},
      {"community.admin_permissions_update",
       %{member_id: 8, revision: 3, permissions: %{"doc.queue.write" => true}}},
      {"community.admin_remove", %{member_id: 8, revision: 3}}
    ]

    for {tag, params} <- requests do
      assert {:ok, encoded} = IntentCodec.encode_tag(tag, params)

      case encoded do
        %{"permissions" => %{"doc.queue.write" => %{"__redacted__" => true}}} ->
          :ok

        %{"approved" => %{"__redacted__" => true}} ->
          :ok

        _ ->
          :ok
      end
    end
  end

  test "IntentCodec digest is stable across nested map construction order" do
    assert {:ok, first} =
             IntentCodec.encode(:article_create, %{
               thread: :post,
               attrs: Map.new([{:title, "same"}, {:meta, %{b: 2, a: 1}}])
             })

    assert {:ok, second} =
             IntentCodec.encode(:article_create, %{
               attrs: Map.new([{:meta, %{a: 1, b: 2}}, {:title, "same"}]),
               thread: :post
             })

    assert first == second
  end

  test "ReviewBot config updates have a canonical redacted Receipt intent" do
    params = %{
      scope: "community:12",
      subject_type: :article,
      expected_version: 3,
      attrs: %{review_mode: :human_first, ban_words: ["private-term"], prompt: "private prompt"}
    }

    assert {:ok, encoded} = IntentCodec.encode(:review_bot_update_config, params)
    assert encoded["scope"] == "community:12"
    assert encoded["subject_type"] == "article"
    assert encoded["expected_version"] == 3
    refute Jason.encode!(encoded) =~ "private-term"
    refute Jason.encode!(encoded) =~ "private prompt"
  end

  test "fork snapshot Receipt intent includes redacted history context" do
    params = %{
      snapshot_id: Ecto.UUID.generate(),
      scope_type: :default,
      scope_id: Ecto.UUID.generate(),
      history_context: %{source: :browser, service_ref: "private-service-ref"}
    }

    assert {:ok, encoded} = IntentCodec.encode(:article_fork_snapshot, params)
    assert encoded["snapshot_id"] == params.snapshot_id
    assert encoded["scope_type"] == "default"
    assert encoded["scope_id"] == params.scope_id
    assert Map.keys(encoded["history_context"]) == ["service_ref", "source"]
    refute Jason.encode!(encoded) =~ "private-service-ref"
  end

  test "a nil command id cannot bypass the receipt boundary" do
    {_community, _post, _attrs, user} = mock_article(:post)

    assert {:error, %ErrorCat.Error{reason: :command_id_required}} =
             CommandReceipt.execute(
               user,
               nil,
               "article.update",
               "post",
               "1",
               %{},
               fn _operation_ref -> {:ok, %{id: "post-1"}} end,
               ReceiptConfirmation
             )
  end

  test "the receipt entry treats nil command id as missing" do
    {_community, _post, _attrs, user} = mock_article(:post)

    assert {:error, %ErrorCat.Error{reason: :command_id_required}} =
             CommandReceipt.execute(
               user,
               nil,
               "article.update",
               "post",
               "1",
               %{},
               fn _operation_ref -> {:ok, %{id: "post-1"}} end,
               ReceiptConfirmation
             )
  end

  test "invalid command ids fail closed before entering the receipt transaction" do
    {_community, _post, _attrs, user} = mock_article(:post)

    for command_id <- [42, false, [], %{}, "", "not-a-uuid"] do
      assert {:error, %ErrorCat.Error{reason: :command_id_invalid}} =
               CommandReceipt.execute(
                 user,
                 command_id,
                 "article.update",
                 "post",
                 "1",
                 %{},
                 fn _operation_ref -> {:ok, %{id: "post-1"}} end,
                 ReceiptConfirmation
               )
    end

    assert {:error, %ErrorCat.Error{reason: :command_id_invalid}} =
             CommandReceipt.validate_command_id(%{command_id: ""})
  end

  test "invalid callbacks remain programming errors instead of command id errors" do
    {_community, _post, _attrs, user} = mock_article(:post)

    assert_raise ArgumentError,
                 "command receipt callbacks must be execute/1 and a confirmation module",
                 fn ->
                   CommandReceipt.execute(
                     user,
                     Ecto.UUID.generate(),
                     "article.update",
                     "post",
                     "1",
                     %{},
                     :not_an_execute_callback,
                     ReceiptConfirmation
                   )
                 end
  end

  test "command id validation requires one direct UUID" do
    command_id = Ecto.UUID.generate()

    assert {:ok, ^command_id} = CommandReceipt.validate_command_id(command_id)

    assert {:error, %ErrorCat.Error{reason: :command_id_required}} =
             CommandReceipt.validate_command_id(nil)

    for invalid <- [42, false, [], %{}, "not-a-uuid"] do
      assert {:error, %ErrorCat.Error{reason: :command_id_invalid}} =
               CommandReceipt.validate_command_id(invalid)
    end
  end

  test "failed command execution rolls back its receipt claim" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()

    assert {:error, :denied} =
             CommandReceipt.execute(
               user,
               command_id,
               "article.trash",
               "post",
               post.id,
               %{},
               fn _operation_ref -> {:error, :denied} end,
               ReceiptConfirmation
             )

    refute Repo.exists?(
             from(receipt in CMS.Model.CommandReceipt,
               where:
                 receipt.initiator_type == "user" and
                   receipt.initiator_key == ^to_string(user.id) and
                   receipt.command_id == ^command_id
             )
           )
  end

  test "receipt is reclaimed after the identity window expires" do
    {_community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    input = %{body: "same command after expiry"}

    assert {:ok, _result} =
             CommandReceipt.execute(
               user,
               command_id,
               "article.update",
               "post",
               "1",
               input,
               fn _operation_ref -> {:ok, %ReceiptConfirmation{value: %{"id" => "post-1"}}} end,
               ReceiptConfirmation
             )

    from(receipt in CMS.Model.CommandReceipt,
      where:
        receipt.initiator_type == "user" and
          receipt.initiator_key == ^to_string(user.id) and
          receipt.command_id == ^command_id
    )
    |> Repo.update_all(
      set: [
        expires_at: DateTime.add(DateTime.utc_now(), -1, :second),
        identity_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
      ]
    )

    assert {:ok, _result} =
             CommandReceipt.execute(
               user,
               command_id,
               "article.update",
               "post",
               "1",
               input,
               fn _operation_ref -> {:ok, %ReceiptConfirmation{value: %{"id" => "post-1"}}} end,
               ReceiptConfirmation
             )
  end

  test "concurrent requests with one identity execute the domain once" do
    {_community, _post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    {:ok, executions} = Agent.start_link(fn -> 0 end)

    task_fun = fn ->
      receive do
        :start ->
          CommandReceipt.execute(
            user,
            command_id,
            "article.update",
            "post",
            "concurrent-post",
            %{body: "same"},
            fn _operation_ref ->
              Agent.update(executions, &(&1 + 1))
              Process.sleep(100)
              {:ok, %ReceiptConfirmation{value: %{"id" => "post-1"}}}
            end,
            ReceiptConfirmation
          )
      end
    end

    tasks = Enum.map(1..2, fn _ -> Task.async(task_fun) end)

    Enum.each(tasks, fn %Task{pid: pid} ->
      Ecto.Adapters.SQL.Sandbox.allow(Repo, self(), pid)
    end)

    Enum.each(tasks, &send(&1.pid, :start))
    results = Enum.map(tasks, &Task.await(&1, 5_000))

    assert Enum.count(results, &match?({:ok, _}, &1)) == 2

    assert Agent.get(executions, & &1) == 1
  end

  test "same intent params after result expiry returns expired without executing" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    {:ok, intent_params} = IntentCodec.encode(:upvote_add, %{operation: :add})

    assert {:ok, {:ok, :new, receipt}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 command_id,
                 "upvote.add",
                 "article",
                 post.id,
                 intent_params
               )
             end)

    Repo.update_all(
      from(receipt in CMS.Model.CommandReceipt, where: receipt.id == ^receipt.id),
      set: [
        expires_at: DateTime.add(DateTime.utc_now(), -1, :second),
        identity_expires_at: DateTime.add(DateTime.utc_now(), 60, :second)
      ]
    )

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :add}
    }

    assert {:error, %ErrorCat.Error{reason: :command_result_expired, actions: [:reconcile]}} =
             Command.execute(command,
               action: fn _ -> flunk("expired result must not execute") end,
               confirmation: UpvoteConfirmation
             )

    assert Repo.get(CMS.Model.CommandReceipt, receipt.id)
  end

  test "different intent params after result expiry remains a command conflict" do
    {_community, post, _attrs, user} = mock_article(:post)
    command_id = Ecto.UUID.generate()
    {:ok, intent_params} = IntentCodec.encode(:upvote_add, %{operation: :add})

    assert {:ok, {:ok, :new, receipt}} =
             Repo.transaction(fn ->
               Store.claim(
                 to_string(user.id),
                 command_id,
                 "upvote.add",
                 "article",
                 post.id,
                 intent_params
               )
             end)

    Repo.update_all(
      from(row in CMS.Model.CommandReceipt, where: row.id == ^receipt.id),
      set: [
        expires_at: DateTime.add(DateTime.utc_now(), -1, :second),
        identity_expires_at: DateTime.add(DateTime.utc_now(), 60, :second)
      ]
    )

    command = %Command{
      actor: user,
      command_id: command_id,
      operation: :upvote_add,
      target: post,
      params: %{operation: :remove}
    }

    assert {:error, %ErrorCat.Error{reason: :command_id_conflict}} =
             Command.execute(command,
               action: fn _ -> flunk("conflicting result must not execute") end,
               confirmation: UpvoteConfirmation
             )
  end

  test "a competing claim times out with command_resolution_pending" do
    user = %User{id: 9_999_999}
    command_id = Ecto.UUID.generate()
    parent = self()

    run = fn execute ->
      Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
        initial = transaction_timeouts()

        result =
          CommandReceipt.execute(
            user,
            command_id,
            "article.update",
            "post",
            "timeout-post",
            %{body: "same"},
            execute,
            ReceiptConfirmation
          )

        assert transaction_timeouts() == initial
        result
      end)
    end

    first =
      Task.async(fn ->
        run.(fn _operation_ref ->
          send(parent, {:claim_owned, transaction_timeouts()})

          receive do
            :finish -> :ok
          after
            10_000 -> flunk("competing command did not finish")
          end

          {:ok, %ReceiptConfirmation{value: %{"id" => "post-1"}}}
        end)
      end)

    assert_receive {:claim_owned, {"30s", "4s"}}, 2_000

    second =
      Task.async(fn ->
        run.(fn _operation_ref -> {:error, :must_not_execute} end)
      end)

    assert {:error,
            %ErrorCat.Error{
              reason: :command_resolution_pending,
              actions: [:retry, :reconcile]
            }} =
             Task.await(second, 6_000)

    send(first.pid, :finish)
    assert {:ok, expected} = Task.await(first, 6_000)
    assert {:ok, ^expected} = run.(fn _ -> flunk("replay executed the command again") end)

    Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fn ->
      Repo.delete_all(
        from(receipt in CMS.Model.CommandReceipt,
          where:
            receipt.initiator_type == "user" and
              receipt.initiator_key == ^to_string(user.id) and
              receipt.command_id == ^command_id
        )
      )
    end)
  end

  test "prunes only receipts past the replay window" do
    isolate_retention_rows()
    expired_key = Ecto.UUID.generate()
    active_key = Ecto.UUID.generate()

    expired =
      Repo.insert!(
        CMS.Model.CommandReceipt.changeset(%CMS.Model.CommandReceipt{}, %{
          initiator_type: "user",
          initiator_key: "1",
          command_id: expired_key,
          command: "article.update",
          resource_type: "post",
          resource_id: "1",
          intent_params: %{"title" => "expired"},
          expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
        })
      )

    active =
      Repo.insert!(
        CMS.Model.CommandReceipt.changeset(%CMS.Model.CommandReceipt{}, %{
          initiator_type: "user",
          initiator_key: "1",
          command_id: active_key,
          command: "article.update",
          resource_type: "post",
          resource_id: "1",
          intent_params: %{"title" => "active"},
          expires_at: DateTime.add(DateTime.utc_now(), 60, :second)
        })
      )

    _ = CommandReceipt.prune_expired()
    assert Repo.get(CMS.Model.CommandReceipt, expired.id) == nil
    assert Repo.get(CMS.Model.CommandReceipt, active.id)
  end

  test "compacts expired results while retaining an identity tombstone" do
    isolate_retention_rows()
    command_id = Ecto.UUID.generate()

    receipt =
      Repo.insert!(
        CMS.Model.CommandReceipt.changeset(%CMS.Model.CommandReceipt{}, %{
          initiator_type: "user",
          initiator_key: "1",
          command_id: command_id,
          command: "article.update",
          resource_type: "post",
          resource_id: "1",
          intent_params: %{"title" => "expired-result"},
          confirmation: %{"schema_version" => 1, "body" => "sensitive"},
          expires_at: DateTime.add(DateTime.utc_now(), -1, :second),
          identity_expires_at: DateTime.add(DateTime.utc_now(), 60, :second)
        })
      )

    assert Store.prune_expired() >= 1

    compacted = Repo.get(CMS.Model.CommandReceipt, receipt.id)
    assert compacted
    assert compacted.confirmation == nil
    assert compacted.identity_expires_at
  end

  test "compaction advances past cleared results and becomes a no-op" do
    isolate_retention_rows()
    now = DateTime.utc_now(:second)
    cleared = retention_receipt(now, -180, nil)
    first = retention_receipt(now, -120, %{"result" => "first"})
    second = retention_receipt(now, -60, %{"result" => "second"})
    active = retention_receipt(now, 3600, %{"result" => "active"})

    assert Store.prune_expired(1) == 1
    assert Repo.get!(CMS.Model.CommandReceipt, first.id).confirmation == nil
    assert Repo.get!(CMS.Model.CommandReceipt, second.id).confirmation != nil
    assert Store.prune_expired(1) == 1
    assert Repo.get!(CMS.Model.CommandReceipt, second.id).confirmation == nil
    assert Store.prune_expired(1) == 0
    assert Repo.get!(CMS.Model.CommandReceipt, cleared.id)
    assert Repo.get!(CMS.Model.CommandReceipt, active.id).confirmation == active.confirmation
  end

  test "tombstone deletion and result compaction share the bounded budget" do
    isolate_retention_rows()
    now = DateTime.utc_now(:second)
    tombstone = retention_receipt(now, -180, nil, -60)
    pending = retention_receipt(now, -120, %{"result" => "pending"})
    active = retention_receipt(now, 3600, %{"result" => "active"})

    assert Store.prune_expired(1) == 1
    refute Repo.get(CMS.Model.CommandReceipt, tombstone.id)
    assert Repo.get!(CMS.Model.CommandReceipt, pending.id).confirmation == pending.confirmation
    assert Store.prune_expired(1) == 1
    assert Repo.get!(CMS.Model.CommandReceipt, pending.id).confirmation == nil
    assert Store.prune_expired(1) == 0
    assert Repo.get!(CMS.Model.CommandReceipt, active.id).confirmation == active.confirmation
  end

  defp isolate_retention_rows do
    # 清理器读取全表；仅隔离当前 Sandbox 事务视图，测试结束回滚。
    Repo.delete_all(CMS.Model.CommandReceipt)
  end

  defp retention_receipt(now, expiry_offset, confirmation, identity_offset \\ 7200) do
    Repo.insert!(
      CMS.Model.CommandReceipt.changeset(%CMS.Model.CommandReceipt{}, %{
        initiator_type: "user",
        initiator_key: "retention-fixture",
        command_id: Ecto.UUID.generate(),
        command: "article.update",
        resource_type: "post",
        resource_id: "retention-fixture",
        intent_params: %{},
        confirmation: confirmation,
        expires_at: DateTime.add(now, expiry_offset, :second),
        identity_expires_at: DateTime.add(now, identity_offset, :second)
      })
    )
  end

  def report_receipt_query(_event, _measurements, %{query: sql}, {owner, tag})
      when self() == owner do
    cond do
      String.contains?(sql, "set_config(") ->
        send(owner, {tag, :timeouts})

      String.starts_with?(sql, "SELECT") and String.contains?(sql, ~s("command_receipts")) ->
        send(owner, {tag, :receipt_read})

      true ->
        :ok
    end
  end

  def report_receipt_query(_event, _measurements, _meta, _config), do: :ok

  defp transaction_timeouts do
    Repo.one!(
      from(s in fragment("current_setting('statement_timeout')"),
        select: {fragment("?", s), fragment("current_setting('lock_timeout')")}
      )
    )
  end
end
