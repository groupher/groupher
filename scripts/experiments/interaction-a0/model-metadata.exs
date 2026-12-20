models =
  for target <- ["Post", "Blog", "Changelog", "Doc", "Comment"],
      suffix <- ["ReactionInfo", "EmotionInfo"],
      do: Module.concat([GroupherServer.CMS.Model, target <> suffix])

models =
  models ++
    [
      GroupherServer.CMS.Model.Article,
      GroupherServer.CMS.Model.Comment,
      GroupherServer.CMS.Model.ArticleBinding,
      GroupherServer.CMS.Model.Community,
      GroupherServer.Accounts.Model.User,
      GroupherServer.CMS.Model.ArticleUpvote,
      GroupherServer.CMS.Model.CommentUpvote,
      GroupherServer.CMS.Model.ArticleUserEmotion,
      GroupherServer.CMS.Model.CommentUserEmotion,
      GroupherServer.CMS.Model.ArticleCollect
    ]

rows =
  for model <- models do
    Code.ensure_loaded!(model)
    key = hd(model.__schema__(:primary_key))

    %{
      module: inspect(model),
      table: model.__schema__(:source),
      primary_key: key,
      primary_key_type: inspect(model.__schema__(:type, key)),
      associations:
        for(
          a <- model.__schema__(:associations),
          into: %{},
          do: {a, inspect(model.__schema__(:association, a).owner_key)}
        )
    }
  end

File.write!(
  System.fetch_env!("A0_MODEL_METADATA"),
  Jason.encode!(
    %{scope: "compiled Ecto metadata; no application or database connection started", rows: rows},
    pretty: true
  ) <> "\n"
)

IO.puts("20 concrete model schemas recorded")
