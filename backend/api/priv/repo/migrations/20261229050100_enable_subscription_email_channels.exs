defmodule GroupherServer.Repo.Migrations.EnableSubscriptionEmailChannels do
  @moduledoc "独立邮件渠道默认无授权，既有站内选项不产生邮件记录。"
  use Ecto.Migration

  def up do
    replace_constraint("channel_type IN ('inbox', 'email')")
  end

  def down do
    replace_constraint("channel_type = 'inbox'")
  end

  defp replace_constraint(channels) do
    drop(constraint(:condition_channels, :subs_condition_channels_valid, prefix: "subs"))

    create(
      constraint(:condition_channels, :subs_condition_channels_valid,
        prefix: "subs",
        check: """
          #{channels} AND generation > 0
          AND (enabled_from_boundary IS NULL OR enabled_from_boundary > 0)
        """
      )
    )
  end
end
