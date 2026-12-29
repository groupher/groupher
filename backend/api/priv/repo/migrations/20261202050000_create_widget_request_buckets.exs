defmodule GroupherServer.Repo.Migrations.CreateWidgetRequestBuckets do
  use Ecto.Migration

  def change do
    create table(:widget_request_buckets, prefix: "cms", primary_key: false) do
      add(:subject, :string, primary_key: true)
      add(:minute, :bigint, null: false)
      add(:requests, :integer, null: false)
    end
  end
end
