defmodule GroupherServer.Messaging.DirectEmailAccess do
  @moduledoc """
  发送前按单条理由复核原邮件授权与资源权限。仅邮件的发生也有 Notice，
  无需站内成员。站内读侧始终使用原展示凭据。

      邮件理由 -> 原渠道与当前代次 -> CMS 原来源及当前 Gate
  """

  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  @doc "仅允许本人未撤销的直接理由，缺少任一来源证明时拒绝。"
  def verify_in_transaction(recipient, notice, type, ref)
      when type in ["mention", "comment", "reply"] do
    with true <- Repo.in_transaction?(),
         %{} = row <- reason(recipient, notice, type, ref),
         {:ok, :eligible} <- CMS.verify_direct_email_source(recipient, row) do
      {:ok, :eligible}
    else
      _ -> {:error, :unavailable}
    end
  end

  def verify_in_transaction(_, _, _, _), do: {:error, :unavailable}

  defp reason(recipient, notice, type, ref) do
    Repo.one(
      from(n in "notice_facts",
        join: r in "notice_reasons",
        on: r.notice_id == n.id,
        where: n.id == ^notice and n.recipient_id == ^recipient and is_nil(n.withdrawn_at),
        where:
          n.scope_type == "binding" and n.occurrence_type in ["publication", "edit", "comment"],
        where: r.type == ^type and r.instance_ref == ^ref and is_nil(r.revoked_at),
        where:
          r.authorization_state == "allowed" and r.role_state == "proven" and
            r.email_generation > 0,
        select: %{
          notice_id: n.id,
          scope: {n.scope_type, n.scope_ref},
          occurrence: {n.occurrence_type, n.occurrence_ref},
          occurred_at: n.occurred_at,
          generation: r.email_generation,
          reasons: [{r.type, r.instance_ref, :email}]
        }
      ),
      prefix: "messaging"
    )
  end
end
