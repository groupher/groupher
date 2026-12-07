defmodule GroupherServer.Seed.Comment.Create do
  @moduledoc """
  Records the intent and references of local comments created through Community Publisher.

      run + user + key -> stable command identity -> Publisher -> retained reference
  """
  alias GroupherServer.{FrontDesk, Repo, Seed.Run}

  @threads %{"post" => :post, "blog" => :blog, "changelog" => :changelog, "doc" => :doc}

  @doc "Prepares or reuses the command identity for one local comment."
  def prepare(run, input) do
    with {:ok, context} <- context(run, input) do
      case get_in(context.binding.raw, ["comments", context.key]) do
        nil ->
          entry = %{
            "key" => context.key,
            "commandId" => Ecto.UUID.generate(),
            "digest" => context.digest,
            "community" => context.community,
            "thread" => context.thread,
            "article" => context.article,
            "parent" => context.parent,
            "status" => "pending"
          }

          with {:ok, _} <- put_entry(context, entry), do: {:ok, prepared(context, entry)}

        %{"digest" => digest} = entry when digest == context.digest ->
          {:ok, prepared(context, entry)}

        _ ->
          {:error, :local_test_comment_fixture_conflict}
      end
    end
  end

  @doc "Records the result returned by the real comment publication."
  def record(run, input) do
    with {:ok, context} <- context(run, input),
         %{"digest" => digest, "commandId" => command_id} = entry <-
           get_in(context.binding.raw, ["comments", context.key]),
         true <- digest == context.digest and input["commandId"] == command_id,
         inner_id when is_binary(inner_id) <- input["commentInnerId"],
         true <- Regex.match?(~r/\A[1-9][0-9]*\z/, inner_id),
         true <- is_nil(entry["commentInnerId"]) or entry["commentInnerId"] == inner_id,
         {:ok, comment} <-
           FrontDesk.comment(comment_path(context, inner_id), context.user),
         true <- comment.author_id == context.user.id,
         {:ok, :pass} <- verify_parent(context, comment),
         {:ok, _} <-
           put_entry(
             context,
             Map.merge(entry, %{"commentInnerId" => inner_id, "status" => "confirmed"})
           ) do
      {:ok, %{commentInnerId: inner_id, commandId: command_id}}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_local_test_comment_result}
    end
  end

  @doc "Lists run-owned comment references that cleanup intentionally retains."
  def retained(bindings) do
    Enum.flat_map(bindings, fn binding ->
      Enum.map(binding.raw["comments"] || %{}, fn {_key, entry} ->
        entry
        |> Map.take([
          "key",
          "commandId",
          "community",
          "thread",
          "article",
          "parent",
          "commentInnerId",
          "status"
        ])
        |> Map.put("ownerAlias", binding.raw["alias"])
      end)
    end)
  end

  defp context(
         run,
         %{
           "alias" => alias_name,
           "community" => community,
           "thread" => thread,
           "article" => article,
           "key" => key,
           "markdown" => markdown
         } = input
       ) do
    parent = input["parent"]

    with true <- Run.valid_name?(key),
         true <- is_binary(community) and community != "",
         true <-
           is_binary(thread) and thread in ["post", "blog", "changelog", "doc"],
         true <- is_binary(article) and Regex.match?(~r/\A[1-9][0-9]*\z/, article),
         true <-
           is_nil(parent) or (is_binary(parent) and Regex.match?(~r/\A[1-9][0-9]*\z/, parent)),
         true <-
           is_binary(markdown) and String.trim(markdown) != "" and byte_size(markdown) <= 512_000,
         {:ok, user, binding} <- Run.user(run, alias_name) do
      digest =
        :crypto.hash(:sha256, Jason.encode!([community, thread, article, parent, markdown]))
        |> Base.encode16(case: :lower)

      {:ok,
       %{
         user: user,
         binding: binding,
         key: key,
         community: community,
         thread: thread,
         article: article,
         parent: parent,
         markdown: markdown,
         digest: digest
       }}
    else
      false -> {:error, :invalid_local_test_comment_input}
      {:error, _} = error -> error
    end
  end

  defp context(_, _), do: {:error, :invalid_local_test_comment_input}

  defp comment_path(context, inner_id) do
    %{
      article: %{
        community: context.community,
        thread: Map.fetch!(@threads, context.thread),
        inner_id: context.article
      },
      inner_id: inner_id
    }
  end

  defp verify_parent(%{parent: nil}, %{reply_to_comment_id: nil}), do: {:ok, :pass}

  defp verify_parent(%{parent: parent} = context, comment) when is_binary(parent) do
    case FrontDesk.comment(comment_path(context, parent), context.user) do
      {:ok, %{id: id}} when id == comment.reply_to_comment_id -> {:ok, :pass}
      _ -> {:error, :invalid_local_test_comment_result}
    end
  end

  defp verify_parent(_, _), do: {:error, :invalid_local_test_comment_result}

  defp prepared(context, entry) do
    target = %{
      article: %{
        community: context.community,
        thread: String.upcase(context.thread),
        innerId: context.article
      }
    }

    target = if context.parent, do: Map.put(target, :parentId, context.parent), else: target

    %{
      ownerLogin: context.user.login,
      command: %{
        action: "comment.create",
        commandId: entry["commandId"],
        target: target,
        payload: %{content: %{format: "markdown", markdown: context.markdown}}
      }
    }
  end

  defp put_entry(context, entry) do
    comments = Map.put(context.binding.raw["comments"] || %{}, context.key, entry)

    context.binding
    |> Ecto.Changeset.change(raw: Map.put(context.binding.raw, "comments", comments))
    |> Repo.update()
  end
end
