defmodule GroupherServer.Observer.Mcp.Product do
  @moduledoc """
  按平台和目标社区权限预览并确认 MCP Finding 的产品关联。

      MCP Finding -> 固定预览 -> CMS Gate / Command Receipt -> 产品关联
  """

  import Ecto.Query

  alias GroupherServer.{CMS, Repo}
  alias GroupherServer.Auth.Actor
  alias GroupherServer.CMS.Model.Article
  alias GroupherServer.Observer.Findings.{Model.Finding, Window}
  alias GroupherServer.Observer.Mcp.{Model.ProductLink, ProductConfirmation, Workflow}

  @preview_salt "mcp-finding-product-preview-v1"
  @preview_lifetime 24 * 60 * 60
  @public_tools %{
    "current_user" => "current_user",
    "community_analysis_overview" => "community_analysis_overview",
    "community_analysis_pages" => "community_analysis_pages",
    "community_analysis_sources" => "community_analysis_sources",
    "community_analysis_traffic" => "community_analysis_traffic"
  }

  @doc "验证当前权限和真实目标后返回明确的固定预览。"
  def preview(actor, finding_id, community_slug, product_type, target_ref) do
    with {:ok, context} <- context(actor, finding_id, community_slug, product_type, target_ref) do
      preview_token =
        Phoenix.Token.sign(GroupherServerWeb.Endpoint, @preview_salt, fingerprint(actor, context))

      {:ok,
       %{
         product_type: product_type,
         community_slug: context.community.slug,
         target_ref: context.target_ref,
         title: context.title,
         body: context.body,
         preview_token: preview_token
       }}
    end
  end

  @doc "依据预览确认回执安全地发布反馈帖或建立私有关联。"
  def commit(
        %Actor{user: user} = actor,
        %{
          finding_id: finding_id,
          community_slug: community_slug,
          product_type: product_type,
          command_id: command_id,
          preview_token: preview_token
        } = args
      ) do
    with {:ok, context} <-
           context(actor, finding_id, community_slug, product_type, args[:target_ref]),
         {:ok, digest} <- check_preview(actor, context, preview_token),
         {:ok, %ProductConfirmation{data: %{"link_id" => id}}} <-
           CMS.command_execute(
             %CMS.Command{
               actor: user,
               command_id: command_id,
               operation: :mcp_product_link,
               target: {:mcp_finding, context.finding.finding_id},
               params: %{
                 community_id: context.community.id,
                 product_type: context.product_type,
                 target_ref: context.target_ref,
                 preview: digest
               }
             },
             action: fn _ -> confirm_in_transaction(actor, context, digest) end,
             confirmation: ProductConfirmation
           ),
         %ProductLink{} = link <- Repo.get(ProductLink, id) do
      {:ok, projection(link)}
    else
      nil -> {:error, :mcp_product_target_not_found}
      {:error, _} = error -> error
    end
  end

  def commit(_, _), do: {:error, :invalid_mcp_product_preview}

  @doc "为已由平台入口授权的 MCP Finding 返回私有关联。"
  def links(finding_id) do
    with {:ok, finding} <- finding(finding_id, false),
         {:ok, links} <- links_for([finding.finding_id]) do
      {:ok, Map.get(links, finding.finding_id, [])}
    end
  end

  @doc "为一批已通过平台权限检查的 MCP Finding 一次读取全部私有关联。"
  def links_for([]), do: {:ok, %{}}

  def links_for(ids) when is_list(ids) do
    with {:ok, %{environment: environment}} <- Window.identity(:global) do
      links =
        Repo.all(
          from(link in ProductLink,
            join: finding in Finding,
            on: finding.finding_id == link.finding_id,
            where:
              link.finding_id in ^ids and finding.environment == ^environment and
                finding.scope_key == "global" and finding.source == "mcp",
            order_by: [asc: link.inserted_at, asc: link.id]
          )
        )

      {:ok, Enum.group_by(links, & &1.finding_id, &projection/1)}
    end
  end

  defp context(actor, finding_id, community_slug, product_type, target_ref)
       when is_binary(community_slug) and byte_size(community_slug) <= 128 do
    with {:ok, :pass} <- Workflow.authorize_manage(actor),
         {:ok, finding} <- finding(finding_id, false),
         {:ok, community} <- CMS.resolve_community_ref(community_slug, mode: :internal),
         {:ok, target} <- validate_target(actor, community, product_type, target_ref) do
      context =
        Map.merge(target, %{finding: finding, community: community, product_type: product_type})

      {:ok, public_feedback(context)}
    end
  end

  defp context(_, _, _, _, _), do: {:error, :invalid_mcp_product_preview}

  defp finding(id, lock?) do
    with {:ok, id} <- uuid(id),
         {:ok, %{environment: environment}} <- Window.identity(:global) do
      query =
        from(finding in Finding,
          where:
            finding.finding_id == ^id and finding.source == "mcp" and
              finding.scope_key == "global" and finding.environment == ^environment
        )

      case Repo.one(if(lock?, do: lock(query, "FOR UPDATE"), else: query)) do
        %Finding{} = row -> {:ok, row}
        nil -> {:error, :mcp_finding_not_found}
      end
    end
  end

  defp validate_target(actor, community, :feedback_post, nil) do
    with {:ok, _} <- CMS.check_resource_access(actor.user, :create_article, community) do
      {:ok, %{target_ref: nil}}
    end
  end

  defp validate_target(actor, community, :roadmap, ref) do
    with {:ok, ref} <- uuid(ref),
         {:ok, _} <- CMS.check_resource_access(actor.user, :ticket_update, community),
         {:ok, ^ref} <- CMS.internal_ticket_ref(community, ref, actor.user) do
      {:ok, %{target_ref: ref, target_inner_id: nil, title: "关联路线图 Ticket", body: "仅建立平台内部关联。"}}
    end
  end

  defp validate_target(actor, community, :changelog, ref) do
    with {:ok, ref} <- uuid(ref),
         {:ok, %{thread: :changelog} = article} <-
           CMS.check_resource_access(actor.user, :edit_article, %{
             id: ref,
             thread: :changelog,
             community: community
           }),
         {:ok, binding} <- CMS.resolve_article_binding(article, community) do
      {:ok,
       %{target_ref: ref, target_inner_id: binding.inner_id, title: "关联更新日志", body: "仅建立平台内部关联。"}}
    else
      {:error, _} = error -> error
      _ -> {:error, :mcp_product_target_not_found}
    end
  end

  defp validate_target(_, _, _, _), do: {:error, :invalid_mcp_product_preview}

  defp confirm_in_transaction(actor, context, digest) do
    with {:ok, :pass} <- Workflow.authorize_manage(actor),
         {:ok, finding} <- finding(context.finding.finding_id, true),
         {:ok, context} <- lock_target(actor, %{context | finding: finding}),
         {:ok, ^digest} <- check_fingerprint(actor, context, digest),
         {:ok, link} <- find_or_create(actor, context) do
      {:ok, %ProductConfirmation{data: %{"link_id" => link.id}}}
    end
  end

  defp lock_target(actor, %{product_type: :feedback_post, community: community} = context) do
    with {:ok, canonical} <-
           CMS.authorize_community_workflow_in_transaction(
             actor.user,
             :create_article,
             community
           ) do
      {:ok, public_feedback(%{context | community: canonical})}
    end
  end

  defp lock_target(
         actor,
         %{product_type: :roadmap, community: community, target_ref: ref} = context
       ) do
    with {:ok, canonical} <-
           CMS.authorize_community_workflow_in_transaction(actor.user, :ticket_update, community),
         {:ok, ^ref} <- CMS.internal_ticket_ref(canonical, ref, actor.user) do
      {:ok, %{context | community: canonical}}
    end
  end

  defp lock_target(
         actor,
         %{product_type: :changelog, community: community, target_ref: ref} = context
       ) do
    CMS.with_article_community_check(
      actor.user,
      :edit_article,
      community,
      %Article{id: ref, thread: :changelog},
      fn article ->
        with {:ok, binding} <- CMS.resolve_article_binding(article, community) do
          {:ok, %{context | target_inner_id: binding.inner_id}}
        end
      end
    )
  end

  defp find_or_create(actor, context) do
    query =
      from(link in ProductLink,
        where:
          link.finding_id == ^context.finding.finding_id and
            link.community_id == ^context.community.id and
            link.product_type == ^context.product_type
      )

    query =
      case context.target_ref do
        nil -> query
        ref -> where(query, [link], link.target_ref == ^ref)
      end

    case Repo.one(query) do
      %ProductLink{} = link -> {:ok, link}
      nil -> create_link(actor, context)
    end
  end

  defp create_link(%Actor{user: user}, %{product_type: :feedback_post} = context) do
    attrs = %{title: context.title, body_bag: feedback_body_bag(context.body)}

    with {:ok, %{article: article}} <-
           CMS.create_and_publish_article(context.community, :post, attrs, user,
             command_id: Ecto.UUID.generate()
           ),
         {:ok, binding} <- CMS.resolve_article_binding(article, context.community) do
      insert_link(context, article.id, binding.inner_id)
    end
  end

  defp create_link(_actor, context),
    do: insert_link(context, context.target_ref, context.target_inner_id)

  defp insert_link(context, target_ref, target_inner_id) do
    Repo.insert(%ProductLink{
      finding_id: context.finding.finding_id,
      community_id: context.community.id,
      community_slug: context.community.slug,
      product_type: context.product_type,
      target_ref: target_ref,
      target_inner_id: target_inner_id
    })
  end

  defp projection(link) do
    path =
      case link.product_type do
        :feedback_post -> "post/#{link.target_inner_id}"
        :roadmap -> "kanban/ticket/#{link.target_ref}"
        :changelog -> "changelog/#{link.target_inner_id}"
      end

    link
    |> Map.take([:product_type, :community_slug, :target_ref, :inserted_at])
    |> Map.put(:href, "/#{URI.encode(link.community_slug, &URI.char_unreserved?/1)}/#{path}")
  end

  defp check_preview(actor, context, token) when is_binary(token) and byte_size(token) <= 512 do
    case Phoenix.Token.verify(GroupherServerWeb.Endpoint, @preview_salt, token,
           max_age: @preview_lifetime
         ) do
      {:ok, digest} -> check_fingerprint(actor, context, digest)
      _ -> {:error, :invalid_mcp_product_preview}
    end
  end

  defp check_preview(_, _, _), do: {:error, :invalid_mcp_product_preview}

  defp check_fingerprint(actor, context, digest) do
    if fingerprint(actor, context) == digest do
      {:ok, digest}
    else
      {:error, :invalid_mcp_product_preview}
    end
  end

  defp fingerprint(%Actor{user: user}, context) do
    value = {
      user.id,
      context.finding.finding_id,
      context.finding.component,
      context.finding.detector,
      context.finding.reason,
      context.community.id,
      context.community.slug,
      context.product_type,
      context.target_ref,
      Map.get(context, :target_inner_id),
      context.title,
      context.body
    }

    :sha256
    |> :crypto.hash(:erlang.term_to_binary(value, [:deterministic]))
    |> Base.url_encode64(padding: false)
  end

  defp uuid(id) when is_binary(id) and byte_size(id) == 36 do
    case Ecto.UUID.cast(id) do
      {:ok, canonical} -> {:ok, canonical}
      :error -> {:error, :mcp_product_target_not_found}
    end
  end

  defp uuid(_), do: {:error, :mcp_product_target_not_found}

  defp public_feedback(%{product_type: :feedback_post, finding: finding} = context) do
    tool = Map.get(@public_tools, finding.component, "MCP 工具")

    topic =
      case {finding.detector, finding.reason} do
        {"mcp_parameter_error", "dimension:invalid_enum"} -> "分析维度"
        {"mcp_parameter_error", _} -> "参数校验"
        {"mcp_authorization_rate", "authorization_rate_increase"} -> "授权提示"
        _ -> "使用体验"
      end

    Map.merge(context, %{
      title: "#{tool} #{topic}反馈",
      body: "我们正在改进 #{tool} 的#{topic}。欢迎描述希望完成的任务、遇到的限制和期望的行为。请省略账号信息、凭据和私人内容。"
    })
  end

  defp public_feedback(context), do: context

  defp feedback_body_bag(body) do
    json = Jason.encode!([%{type: "p", children: [%{text: body}]}])

    %{
      json: json,
      markdown: body,
      html: "<p>#{body}</p>",
      plain_text: body,
      digest: body,
      body_hash: :crypto.hash(:sha256, json) |> Base.encode16(case: :lower),
      schema_version: CMS.article_body_schema_version(),
      toc: [],
      thumbnail: %{version: 1, blocks: [%{type: "paragraph", text: body}]}
    }
  end
end
