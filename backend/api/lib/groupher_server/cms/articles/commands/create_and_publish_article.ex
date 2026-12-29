defmodule GroupherServer.CMS.Articles.Commands.CreateAndPublishArticle do
  @moduledoc """
  Creates and publishes an Article within one authenticated command and Receipt transaction.

      createAndPublishArticle -> Gate / publish admission -> Article + WorkingCopy
        -> saved content -> immutable Snapshot -> Public selection -> Receipt confirmation
  """

  use GroupherServer.CommandPipeline,
    adapter: GroupherServer.CMS.CommandPipelineAdapter

  alias GroupherServer.{CMS, Repo, Accounts}
  alias Accounts.Model.User
  alias CMS.Articles.Commands.CreateAndPublishArticleConfirmation, as: Confirmation
  alias CMS.Articles.{PostPublicationJoint, Publication, Tags.Assignment}
  alias CMS.Articles.WorkingCopy.{History, Store}
  alias CMS.Model.{ArticleSnapshot, ArticleWorkingCopy, Community}

  @pipeline operation: :article_create_and_publish_article,
            confirmation: Confirmation,
            target: :command_target,
            params: :command_params

  receipt_pipeline run_receipt(
                     community,
                     thread,
                     attrs,
                     actor,
                     command_id,
                     history_context,
                     check_publish_admission?,
                     command_target,
                     command_params
                   ) do
    gate(fn _target -> CMS.Gate.check_in_transaction(actor, :create_article, community) end)

    change(fn canonical_community, operation_ref ->
      history_context = Map.put(history_context, :causation_command_id, command_id)

      if check_publish_admission? do
        with {:ok, _publish_admission} <-
               CMS.Gate.RateLimit.Publish.check_in_transaction(actor) do
          create_and_publish(
            canonical_community,
            thread,
            attrs,
            actor,
            operation_ref,
            history_context
          )
        end
      else
        create_and_publish(
          canonical_community,
          thread,
          attrs,
          actor,
          operation_ref,
          history_context
        )
      end
    end)

    confirm(fn result ->
      {:ok,
       %Confirmation{
         data: %{
           "article_id" => result.article.id,
           "working_copy_id" => result.working_copy.id,
           "snapshot_id" => result.snapshot.id,
           "command_id" => command_id
         }
       }}
    end)

    present(fn confirmation -> present_confirmation(confirmation) end)
  end

  @doc "Creates and publishes an ordinary Article as one Gate-authorized, retry-safe command."
  def execute(%Community{} = community, thread, attrs, %User{} = actor, opts)
      when is_map(attrs) and is_list(opts) and thread in [:post, :blog, :changelog] do
    command_id = Keyword.fetch!(opts, :command_id)
    check_publish_admission? = Keyword.get(opts, :check_publish_admission?, true)
    history_context = Keyword.get(opts, :history_context, %{source: :browser, service_ref: nil})

    attrs =
      Map.drop(attrs, [
        :widget_submission,
        "widget_submission",
        :article_id,
        "article_id",
        :author,
        "author",
        :community,
        "community",
        :communities,
        "communities",
        :community_id,
        "community_id"
      ])

    with {:ok, attrs} <- publication_attrs(attrs, Keyword.get(opts, :widget_submission), thread) do
      run_receipt(
        community,
        thread,
        attrs,
        actor,
        command_id,
        history_context,
        check_publish_admission?,
        {:article_create_and_publish_article, community.id},
        %{thread: thread, attrs: intent_attrs(attrs), history_context: history_context}
      )
    end
  end

  def execute(_community, _thread, _attrs, _actor, _opts) do
    {:error, :invalid_create_publish_command}
  end

  defp intent_attrs(%{widget_submission: submission, body_bag: body} = attrs) do
    %{
      attrs
      | body_bag: CMS.Widgets.Submissions.body_intent(body),
        widget_submission: Map.delete(submission, :environment)
    }
  end

  defp intent_attrs(attrs), do: attrs

  defp publication_attrs(attrs, nil, _thread), do: {:ok, attrs}

  defp publication_attrs(attrs, submission, :post) when is_map(submission) do
    with true <- Map.get(submission, :visibility, "public") in ["public", "admins_only"],
         {:ok, cat} <- widget_category(Map.get(submission, :category, "feature")),
         {:ok, body} <-
           CMS.Artiment.BodyBag.cast(Map.get(attrs, :body_bag) || Map.get(attrs, "body_bag"),
             thread: :post
           ) do
      title =
        body.plain_text
        |> String.replace(~r/[\s\x{FEFF}]+/u, " ")
        |> String.trim()
        |> String.slice(0, 15)

      if title == "" do
        {:error, CMS.ErrorCat.invalid_body("Widget post requires text")}
      else
        {:ok,
         attrs
         |> Map.drop(["title", "cat"])
         |> Map.merge(%{title: title, cat: cat, widget_submission: submission})}
      end
    else
      false -> {:error, :invalid_widget_visibility}
      {:error, _} = error -> error
    end
  end

  defp publication_attrs(_, _, _), do: {:error, :invalid_widget_submission}

  defp widget_category("idea"), do: {:ok, :idea}
  defp widget_category("qa"), do: {:ok, :qa}
  defp widget_category("feature"), do: {:ok, :idea}
  defp widget_category("bug"), do: {:ok, :bug}
  defp widget_category("discussion"), do: {:ok, :discussion}
  defp widget_category("other"), do: {:ok, nil}
  defp widget_category(_), do: {:error, :invalid_widget_category}

  defp create_and_publish(community, thread, attrs, actor, operation_ref, history_context) do
    {submission, attrs} = Map.pop(attrs, :widget_submission)

    with {:ok, preparation} <- PostPublicationJoint.prepare(thread, [], community.id),
         {:ok, author} <- CMS.Articles.Persist.ensure_author_exists(actor),
         {:ok, article} <-
           CMS.Articles.Identity.create_loaded(
             community,
             thread,
             attrs,
             author,
             operation_ref,
             if(submission && submission[:visibility] == "admins_only",
               do: :admins_only,
               else: :public
             )
           ),
         work_attrs <- Map.merge(attrs, %{scope_type: :default, scope_id: article.id}),
         {:ok, work} <- Store.create_loaded(article, work_attrs, actor, community.id),
         {:ok, _} <- CMS.Widgets.UploadClaims.attach(submission, work),
         {:ok, _} <- CMS.Widgets.Annotations.record(submission, :working_copy_id, work.id),
         event_attrs = History.event_attrs(actor, operation_ref, community.id, history_context, 0),
         {:ok, _created} <-
           History.record_initial_in_transaction(
             article,
             work,
             actor,
             operation_ref,
             Map.put(event_attrs, :type, :create)
           ),
         {:ok, published} <-
           Publication.publish_in_transaction(
             article,
             community,
             %{working_copy_id: work.id, revision: work.revision},
             nil,
             actor,
             operation_ref,
             history_context.causation_command_id
           ),
         {:ok, selection} <-
           History.record_publish_in_transaction(
             article,
             nil,
             published.snapshot.id,
             actor,
             operation_ref,
             %{event_attrs | operation_index: 1, occurred_at: published.public.updated_at}
           ),
         {:ok, _source} <-
           CMS.Widgets.Submissions.record_post(submission, community, article, actor),
         {:ok, _binding_tags} <- sync_community_tags(community, article, attrs, operation_ref),
         {:ok, _source} <- PostPublicationJoint.finish(preparation, published, operation_ref),
         {:ok, _} <- CMS.SearchArtiments.SourceJoint.article(article, operation_ref, :create),
         {:ok, _} <- PostPublicationJoint.selection_changed(preparation, selection) do
      {:ok, Map.put(published, :working_copy, work)}
    end
  end

  defp sync_community_tags(community, article, attrs, operation_ref) do
    case fetch(attrs, :community_tags) do
      :missing ->
        {:ok, :unchanged}

      {:present, tag_ids} ->
        Assignment.overwrite(
          community,
          article.thread,
          article,
          %{community_tags: tag_ids || []},
          operation_ref: operation_ref
        )
    end
  end

  defp fetch(attrs, key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(attrs, key) -> {:present, Map.get(attrs, key)}
      Map.has_key?(attrs, string_key) -> {:present, Map.get(attrs, string_key)}
      true -> :missing
    end
  end

  defp present_confirmation(%Confirmation{
         data: %{
           "article_id" => article_id,
           "working_copy_id" => working_copy_id,
           "snapshot_id" => snapshot_id
         }
       }) do
    with {:ok, article} <- CMS.FrontDesk.article(article_id, mode: :internal),
         %ArticleWorkingCopy{} = work <- Repo.get(ArticleWorkingCopy, working_copy_id),
         true <- work.article_id == article.id,
         %ArticleSnapshot{} = snapshot <- Repo.get(ArticleSnapshot, snapshot_id),
         {:ok, public} <- CMS.Articles.Public.get(article) do
      if public.snapshot_id == snapshot_id do
        {:ok, %{article: article, working_copy: work, snapshot: snapshot, public: public}}
      else
        {:error, CMS.ErrorCat.command_result_unavailable()}
      end
    else
      _ -> {:error, CMS.ErrorCat.command_result_unavailable()}
    end
  end

  defp present_confirmation(_), do: {:error, CMS.ErrorCat.command_result_unavailable()}
end
