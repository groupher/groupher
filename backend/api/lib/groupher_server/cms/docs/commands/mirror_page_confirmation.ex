defmodule GroupherServer.CMS.Docs.Commands.MirrorPageConfirmation do
  @moduledoc """
  记录镜像来源、目标和原始目录版本，重放时复核双方授权。

      镜像结果 -> 来源与目标身份 -> 节点和目录版本 -> 回执编码
      回执解码 -> 权限复核 -> 原始结果
  """
  use GroupherServer.CMS.Command.ConfirmationDefinition,
    operation: :doc_mirror_page,
    data_keys: [
      "community_id",
      "collection_id",
      "source_community_id",
      "source_collection_id",
      "node_id",
      "article_id",
      "tree_revision"
    ],
    field_types: %{
      "community_id" => :integer,
      "collection_id" => :string,
      "source_community_id" => :integer,
      "source_collection_id" => :string,
      "node_id" => :string,
      "article_id" => :string,
      "tree_revision" => :integer
    }
end
