defmodule GroupherServer.CMS.Widgets.Submissions do
  @moduledoc """
  Validates Widget origin and page provenance inside the publication transaction.

  发言创建 -> Submissions -> Widget 来源详情
  """
  import Ecto.Query
  alias GroupherServer.{CMS, Repo}

  alias CMS.Model.{
    Article,
    ArticleBinding,
    Author,
    Comment,
    Community,
    CommunityWidget,
    WidgetSubmission
  }

  @doc "Publishes a trusted publisher BodyBag as the verified author of a Widget Post."
  def publish_widget_post(
        public_id,
        origin,
        token,
        path,
        category,
        body_bag,
        command_id,
        annotations \\ [],
        attachments \\ [],
        environment \\ nil,
        visibility \\ "public"
      ) do
    GroupherServer.CMS.Widgets.PostingCredentials.with_submission(
      public_id,
      origin,
      token,
      fn evidence ->
        installation = evidence.installation

        source = %{
          widget_id: installation.id,
          public_id: public_id,
          origin: origin,
          path: path,
          environment:
            CMS.Widgets.Policy.environment(environment, installation.capture_environment),
          annotations: annotations,
          attachments: attachments,
          upload_scope: %{
            community_id: installation.community_id,
            author_id: evidence.author.id,
            command_id: command_id
          },
          category: category
        }

        # Existing public receipts were recorded before the audience selector.
        source =
          if visibility == "public", do: source, else: Map.put(source, :visibility, visibility)

        GroupherServer.CMS.Articles.create_and_publish_article(
          installation.community,
          :post,
          %{body_bag: body_bag},
          evidence.author,
          command_id: command_id,
          widget_submission: source
        )
      end
    )
  end

  @doc "Creates a reply on the Post binding of the verified installation."
  def publish_widget_reply(public_id, origin, token, %{"postInnerId" => post_id} = params) do
    CMS.Widgets.PostingCredentials.with_submission(public_id, origin, token, fn evidence ->
      widget = evidence.installation
      community = widget.community

      source = %{
        widget_id: widget.id,
        public_id: public_id,
        origin: origin,
        path: params["path"],
        environment:
          CMS.Widgets.Policy.environment(params["environment"], widget.capture_environment),
        attachments: Map.get(params, "attachments", []),
        annotations: Map.get(params, "annotations", [])
      }

      with true <- is_integer(post_id) and post_id > 0,
           {:ok, body} <- CMS.Artiment.BodyBag.cast(params["bodyBag"], thread: :post),
           true <- String.trim(body.plain_text) != "",
           body = params["bodyBag"],
           %ArticleBinding{} = binding <-
             Repo.get_by(ArticleBinding,
               community_id: community.id,
               thread: :post,
               inner_id: post_id
             ),
           %Article{} = article <- Repo.get(Article, binding.article_id) do
        case Map.fetch(params, "commentInnerId") do
          :error ->
            CMS.Comments.Commands.Create.widget_comment(
              %{article | community: community},
              body,
              evidence.author,
              params["commandId"],
              source
            )

          {:ok, id} when is_integer(id) and id > 0 ->
            case Repo.get_by(Comment, article_id: article.id, inner_id: id) do
              %Comment{} = parent ->
                CMS.Comments.Commands.Create.reply(
                  parent,
                  body,
                  evidence.author,
                  params["commandId"],
                  community,
                  false,
                  source
                )

              nil ->
                {:error, :invalid_reply_target}
            end

          _ ->
            {:error, :invalid_reply_target}
        end
      else
        {:error, _} = error -> error
        _ -> {:error, :invalid_widget_reply}
      end
    end)
  end

  @doc "Binds retries to editor input and schema version. Rendering may vary between publisher processes."
  def body_intent(body) do
    %{
      json: Map.get(body, :json) || Map.get(body, "json"),
      schema_version:
        Map.get(body, :schema_version) || Map.get(body, "schemaVersion") ||
          Map.get(body, "schema_version")
    }
  end

  @doc "Loads public signatures for one page of Article or Comment owners in one query."
  def content_authors(owner, ids) do
    query =
      case owner do
        :article ->
          from(article in Article,
            join: author in Author,
            on: author.id == article.author_id,
            join: user in assoc(author, :user),
            left_join: submission in WidgetSubmission,
            on: submission.article_id == article.id,
            where: article.id in ^ids,
            select: {article.id, article.id, user, submission.widget_id, submission.author_number}
          )

        :comment ->
          from(comment in Comment,
            join: user in assoc(comment, :author),
            left_join: submission in WidgetSubmission,
            on: submission.comment_id == comment.id,
            where: comment.id in ^ids,
            select:
              {comment.id, comment.article_id, user, submission.widget_id,
               submission.author_number}
          )
      end

    results =
      Map.new(Repo.all(query), fn {id, root, user, installation, number} ->
        {id, {user, installation, root, number}}
      end)

    {:ok, results}
  end

  def record_post(nil, _community, _article, _author), do: {:ok, nil}

  def record_post(source, %Community{} = community, %Article{thread: :post, id: id}, author) do
    record(source, community, %WidgetSubmission{
      article_id: id,
      author_number: author_number(id, author)
    })
  end

  def record_post(_, _, _, _), do: {:error, :invalid_widget_submission}

  def record_comment(nil, _, _, _, _), do: {:ok, nil}

  def record_comment(
        source,
        %Community{} = community,
        %Comment{id: id} = comment,
        command_id,
        author
      ) do
    source =
      Map.put(source, :upload_scope, %{
        community_id: community.id,
        author_id: comment.author_id,
        command_id: command_id
      })

    number = author_number(comment.article_id, author)

    with {:ok, submission} <-
           record(source, community, %WidgetSubmission{comment_id: id, author_number: number}),
         {:ok, _} <- CMS.Widgets.UploadClaims.attach(source, comment),
         {:ok, _} <- CMS.Widgets.Annotations.record(source, :comment_id, id) do
      {:ok, submission}
    end
  end

  defp author_number(_, %{type: :registered}), do: nil

  defp author_number(root, %{id: user, type: :anonymous}) do
    # Serialize allocation per discussion until the speech transaction commits.
    Repo.one!(from(a in Article, where: a.id == ^root, select: a.id, lock: "FOR NO KEY UPDATE"))

    next_number =
      from(n in "widget_author_numbers",
        prefix: "cms",
        where: n.article_id == type(^root, Ecto.UUID),
        select: %{
          article_id: type(^root, Ecto.UUID),
          user_id: type(^user, :integer),
          number: coalesce(max(n.number), 0) + 1
        }
      )

    keep_number = from(n in "widget_author_numbers", update: [set: [number: n.number]])

    {1, [%{number: number}]} =
      Repo.insert_all("widget_author_numbers", next_number,
        prefix: "cms",
        conflict_target: [:article_id, :user_id],
        on_conflict: keep_number,
        returning: [:number]
      )

    number
  end

  defp record(
         %{widget_id: id, public_id: public_id, origin: origin, path: path} = source,
         %Community{id: community_id},
         owner
       )
       when is_integer(id) and is_binary(origin) and is_binary(path) and byte_size(path) <= 4096 do
    with {keys, capture?} <-
           Repo.one(
             from(w in CommunityWidget,
               where:
                 w.id == ^id and w.public_id == ^public_id and w.enabled and
                   w.community_id == ^community_id and ^origin in w.allowed_origins,
               select: {w.url_query_allowlist, w.capture_environment},
               lock: "FOR SHARE"
             )
           ),
         {:ok, clean_path} <- CMS.Widgets.Policy.submission_path(path, keys) do
      environment = CMS.Widgets.Policy.environment(source[:environment], capture?)

      Repo.insert(%{
        owner
        | widget_id: id,
          origin: origin,
          path: clean_path,
          environment: environment
      })
    else
      _ -> {:error, :invalid_widget_submission}
    end
  end

  defp record(_, _, _), do: {:error, :invalid_widget_submission}
end
