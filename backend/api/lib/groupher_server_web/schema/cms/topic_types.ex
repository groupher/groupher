defmodule GroupherServerWeb.Schema.CMS.TopicTypes do
  @moduledoc """
  本人话题管理。社区由 FrontDesk 解析，条件由服务端构造。

      登录 -> 当前社区 -> 本人条件与命令回执
  """
  use Helper.GqlSchemaSuite

  enum :post_topic_field do
    value(:title)
    value(:full_text)
  end

  object :post_topic_receipt do
    field(:subscription_id, non_null(:id))
    field(:condition_id, non_null(:id))
    field(:revision, non_null(:integer))
  end

  object :post_topic do
    import_fields(:post_topic_receipt)
    field(:paused, non_null(:boolean))
    field(:email_enabled, non_null(:boolean))
    field(:keyword, :string)
    field(:field, :post_topic_field)
  end

  object :post_topic_update do
    field(:current, non_null(list_of(non_null(:post_topic))))
    field(:receipt, non_null(:post_topic_receipt))
  end

  object :topic_queries do
    @desc "本人在当前社区的未结束话题条件。"
    field :own_post_topics, non_null(list_of(non_null(:post_topic))) do
      arg(:community, non_null(:string))
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Topics.list/3)
    end
  end

  object :topic_mutations do
    @desc "本人创建、暂停、恢复、取消单个话题条件，或单独开关邮件提醒。"
    field :update_post_topic, :post_topic_update do
      arg(:community, non_null(:string))
      arg(:command_id, non_null(:id))
      arg(:action, non_null(:community_subscription_action))
      arg(:subscription_id, non_null(:id))
      arg(:condition_id, non_null(:id))
      arg(:revision, non_null(:integer))
      arg(:field, :post_topic_field)
      arg(:keyword, :string)
      middleware(M.Authorize, :login)
      middleware(M.FrontDesk, :community)
      resolve(&R.CMS.Topics.update/3)
    end
  end
end
