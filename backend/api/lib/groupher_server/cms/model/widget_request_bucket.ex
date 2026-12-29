defmodule GroupherServer.CMS.Model.WidgetRequestBucket do
  @moduledoc """
  Stores the request count for one installation or IP and its database minute.

      Hashed subject -> WidgetRequestBucket -> shared request count
  """
  use Ecto.Schema

  @schema_prefix "cms"
  @primary_key {:subject, :string, autogenerate: false}
  schema "widget_request_buckets" do
    field(:minute, :integer)
    field(:requests, :integer)
  end
end
