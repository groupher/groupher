defmodule GroupherServer.Test.Subs.MatchRegistry do
  @moduledoc "供 Subs 和 CMS 联验显式使用的隔离 EventHub 装配。"

  alias GroupherServer.EventHub

  defmodule Facts do
    use GroupherServer.EventHub

    event(:subs_match_created,
      required: [:match_ref, :recipient_id, :scope_ref, :occurrence_ref, :target_ref],
      identity: [:match_ref],
      compare: [:recipient_id, :scope_ref, :occurrence_ref, :target_ref],
      validator: :valid?,
      require_suboperation: true
    )

    def valid?(payload) do
      Enum.all?([:match_ref, :occurrence_ref, :target_ref], fn field ->
        value = Map.fetch!(payload, field)
        is_binary(value) and Ecto.UUID.cast(value) == {:ok, value}
      end) and
        Enum.all?([:recipient_id, :scope_ref], fn field ->
          value = Map.fetch!(payload, field)
          is_integer(value) and value > 0
        end)
    end
  end

  defmodule Inbox do
    use GroupherServer.EventHub, key: :isolated_subs_inbox

    listen([:subs_match_created])

    @impl true
    def handle(_, _), do: {:ok, :completed}
  end

  def registry! do
    EventHub.Registry.assemble!(
      [Facts, Inbox],
      [isolated_subs_inbox: :runner],
      [],
      [],
      %{instance: "test", build: "subs-match"}
    )
  end
end
