defmodule GroupherServer.CMS.Interactions.Events do
  @moduledoc """
  在互动命令事务内登记有效变化的可靠源事件，保存受理时的绑定、作者与事实身份。

      Gate -> Fact -> InteractionEvent -> Receipt
  """

  import Ecto.Query

  alias GroupherServer.{Accounts, CMS, Repo}
  alias Accounts.Model.User
  alias CMS.Interactions.{ErrorCat, Model.InteractionEvent}
  alias CMS.Model.{Article, ArticleBinding, Community}

  @doc "在认领新命令后、变更 Fact 前检查本节点写入保护。"
  def admit_write do
    if Application.get_env(:groupher_server, :interaction_write_protected, false) do
      {:error, ErrorCat.interaction_write_overloaded()}
    else
      {:ok, :admitted}
    end
  end

  @doc "登记一次 Post 点赞或撤赞的有效事实变化。"
  def post_upvote(
        %Article{id: article_id, community: %Community{id: community_id}, thread: :post},
        %User{id: actor_id},
        action,
        fact_id,
        operation_ref
      )
      when action in [:add, :remove] and is_integer(fact_id) do
    occurred_at = DateTime.utc_now(:second)
    event_id = Ecto.UUID.generate()
    fact_ref = "article_upvote/#{fact_id}"
    suboperation_ref = "article/#{article_id}/upvote/fixed/#{action}/#{fact_ref}"

    source =
      from(binding in ArticleBinding,
        join: article in assoc(binding, :article),
        join: author in assoc(article, :author),
        where: binding.article_id == ^article_id and binding.community_id == ^community_id,
        select: %{
          id: type(^event_id, Ecto.UUID),
          operation_ref: type(^operation_ref, Ecto.UUID),
          suboperation_ref: type(^suboperation_ref, :string),
          target_type: "article",
          stable_target_ref: type(^article_id, :string),
          article_thread: "post",
          article_ref: article.id,
          binding_ref: binding.id,
          community_ref: binding.community_id,
          type: "upvote",
          emotion: "fixed",
          action: type(^Atom.to_string(action), :string),
          fact_ref: type(^fact_ref, :string),
          identity_ref: type(^actor_id, :integer),
          author_user_ref: author.user_id,
          rule_version: 1,
          occurred_at: type(^occurred_at, :utc_datetime),
          payload_version: 1,
          wakeup_pending: true,
          available_at: type(^occurred_at, :utc_datetime),
          inserted_at: type(^occurred_at, :utc_datetime),
          updated_at: type(^occurred_at, :utc_datetime)
        }
      )

    case Repo.insert_all(InteractionEvent, source) do
      {1, _} -> {:ok, event_id}
      {0, _} -> {:error, :interaction_event_binding_missing}
    end
  end
end
