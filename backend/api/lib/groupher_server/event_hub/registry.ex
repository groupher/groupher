defmodule GroupherServer.EventHub.Registry do
  @moduledoc """
  应用装配、双向查询与版本校验。仅使用当前构建内的模块。

      静态装配 -> 类型与监听键索引 -> 查询
  """

  @scopes %{
    doc_import: %{
      modules: [GroupherServer.CMS.Import.Dispatch],
      execution: [doc_import_dispatch: :external],
      unused: [],
      derived: []
    },
    follow: %{
      modules: [GroupherServer.Accounts.Fans.Fact, GroupherServer.Accounts.Fans.Delivery],
      execution: [follow_notice: :runner],
      unused: [],
      derived: []
    },
    ticket_notice: %{
      modules: [GroupherServer.CMS.Tickets.NoticeFact, GroupherServer.CMS.Tickets.NoticeDelivery],
      execution: [ticket_notice: :runner],
      unused: [ticket_notice_basis: "原收件人的角色凭据分页"],
      derived: []
    },
    search: %{
      modules: [GroupherServer.CMS.SearchArtiments.SourceEvents],
      execution: [artiment_search: :runner],
      unused: [],
      derived: [artiment_search: :artiment_search_page, artiment_search: :artiment_search_module]
    },
    direct_mentions: %{
      modules: [
        GroupherServer.CMS.Comments.NoticeFact,
        GroupherServer.CMS.Comments.NoticeDelivery,
        GroupherServer.CMS.Comments.NoticeReview,
        GroupherServer.CMS.Articles.EditMention,
        GroupherServer.CMS.Articles.PublicationMentionSource,
        GroupherServer.CMS.Articles.FirstMention
      ],
      execution: [
        post_comment_notice: :runner,
        post_comment_review: :runner,
        article_edit_mention: :runner,
        article_first_mention: :runner
      ],
      unused: [
        post_comment_started: "原创建范围锚点",
        post_comment_opened: "首次可见凭据",
        doc_comment_notice_deferred: "原 Doc 等待凭据",
        article_edit_mention_waiting: "等待原编辑范围首次合法公开",
        article_publication_mention_waiting: "等待原发布范围首次合法公开",
        article_first_mention_suspended: "原首发未证等待期限"
      ],
      derived: [
        post_comment_review: :post_comment_review_page,
        post_comment_review: :post_comment_notice_rechecked,
        post_comment_notice: :doc_comment_notice_deferred,
        article_first_mention: :article_first_mention_suspended
      ]
    },
    post_subscriptions: %{
      modules: [
        GroupherServer.CMS.Articles.PostPublicationEvents,
        GroupherServer.CMS.Articles.PostDirectEvents,
        GroupherServer.Subs.MatchEvents,
        GroupherServer.Subs.MatchRechecks,
        GroupherServer.Subs.ResourceEvents,
        GroupherServer.Subs.TopicEvents,
        GroupherServer.Subs.TopicInbox,
        GroupherServer.Subs.TopicScan
      ],
      execution: [
        subs_post_publication: :runner,
        isolated_post_direct: :runner,
        isolated_subs_inbox: :runner,
        isolated_subs_recheck: :runner,
        isolated_subs_resource: :runner,
        isolated_topic_inbox: :runner,
        controlled_topic_scan: :runner
      ],
      unused: [],
      derived: [
        subs_post_publication: :subs_post_scan_page,
        subs_post_publication: :subs_post_restored,
        subs_post_publication: :subs_post_recovery_match,
        subs_post_publication: :subs_match_created,
        isolated_subs_recheck: :subs_match_recheck_page,
        isolated_subs_recheck: :subs_match_recheck,
        isolated_subs_resource: :subs_post_resource_matched,
        controlled_topic_scan: :subs_post_topic_matched,
        controlled_topic_scan: :subs_post_topic_restore_page,
        controlled_topic_scan: :subs_post_topic_restore_condition,
        controlled_topic_scan: :subs_post_topic_restore_match,
        controlled_topic_scan: :subs_post_topic_scan_page,
        controlled_topic_scan: :subs_post_topic_pending_condition,
        controlled_topic_scan: :subs_post_topic_recheck_page,
        controlled_topic_scan: :subs_post_topic_recheck_item
      ]
    },
    interaction: %{
      modules: [GroupherServer.CMS.Outbox.InteractionProtocol],
      execution: [interaction_dispatch: :interaction],
      unused: [],
      derived: []
    },
    review: %{
      modules: [GroupherServer.CMS.Review.Source],
      execution: [review_handoff: :handoff],
      unused: [],
      derived: []
    },
    asset_delete: %{
      modules: [GroupherServer.CMS.Assets.DeleteSource],
      execution: [],
      unused: [community_asset_deleted: "删除事务已完成定向交接"],
      derived: []
    },
    community_presentation: %{
      modules: [GroupherServer.CMS.Communities.PresentationSource],
      execution: [],
      unused: [community_presentation_registered: "原事务已交接 CDN 失效"],
      derived: []
    }
  }

  @comment_outbox_modules [
    GroupherServer.CMS.Comments.NoticeFact,
    GroupherServer.CMS.Articles.EditMentionSource,
    GroupherServer.CMS.Articles.FirstMentionSource,
    GroupherServer.CMS.Articles.FirstMentionOrigin,
    GroupherServer.CMS.Articles.PublicationMentionSource
  ]

  @modules Enum.flat_map(@scopes, fn {_, scope} -> scope.modules end)
  @declaration_modules Enum.uniq(@modules ++ @comment_outbox_modules)
  # 只读来源装配复用正式事件的验证器。
  @validator_modules @declaration_modules --
                       [
                         GroupherServer.CMS.Articles.EditMentionSource,
                         GroupherServer.CMS.Articles.FirstMentionSource
                       ]
  @topic_modules [
    GroupherServer.Subs.TopicEvents,
    GroupherServer.Subs.TopicInbox,
    GroupherServer.Subs.TopicScan
  ]
  @topic_listeners [:controlled_topic_scan, :isolated_topic_inbox]
  @test_build Application.compile_env(:groupher_server, :env) == :test
  @runtime_env Application.compile_env(:groupher_server, :env)
  @snapshot {__MODULE__, :registry}
  @ticket_outbox {__MODULE__, :ticket_outbox}
  @comment_outbox {__MODULE__, :comment_outbox}
  @follow_basis {__MODULE__, :follow_basis}
  @post_subscription_sources {__MODULE__, :post_subscription_sources}

  @doc "启动时固定正式装配，禁止运行中由领域模块各自重建。"
  def install! do
    registry = build!()

    identity = %{instance: "accounts-follow", build: "follow-basis-v1"}

    local =
      assemble!(
        [GroupherServer.Accounts.Fans.Fact],
        [],
        [user_followed: "原事务交付", user_unfollowed: "原事务撤销"],
        [],
        identity
      )

    :persistent_term.put(@follow_basis, {local, assemble_scopes!([:follow], identity)})

    ticket_outbox =
      assemble!(
        [GroupherServer.CMS.Tickets.NoticeFact],
        [],
        [
          ticket_noticed: "原事务已登记 Ticket Outbox",
          ticket_notice_basis: "原收件人的角色凭据分页",
          ticket_notice_rechecked: "原事务已登记 Ticket Outbox"
        ],
        [],
        %{instance: "ticket-outbox", build: "ticket-v2"}
      )

    :persistent_term.put(@ticket_outbox, ticket_outbox)

    comment_outbox =
      assemble!(
        @comment_outbox_modules,
        [],
        [
          post_first_visible: "原站内首发事实",
          article_first_mention_delivery: "原事务已登记文章 Outbox",
          article_first_mention_suspended: "原首发未证等待期限",
          article_publication_mention_waiting: "原发布等待公开",
          article_publication_mention_recorded: "原事务已登记文章 Outbox",
          article_publication_mention_retracted: "原事务已登记文章 Outbox",
          article_edit_mention_waiting: "原编辑等待公开",
          article_edit_mention_recorded: "原事务已登记文章 Outbox",
          article_edit_mention_retracted: "原事务已登记文章 Outbox",
          post_comment_started: "原创建范围锚点",
          post_comment_opened: "首次可见凭据",
          doc_comment_notice_deferred: "原 Doc 等待凭据",
          post_comment_noticed: "原事务已登记评论 Outbox",
          post_comment_notice_rechecked: "原事务已登记评论 Outbox",
          post_comment_review_page: "原事务已登记评论 Outbox"
        ],
        [],
        %{instance: "comment-outbox", build: "post-comment-v1"}
      )

    :persistent_term.put(@comment_outbox, comment_outbox)
    :persistent_term.put(@snapshot, registry)
    registry
  end

  @doc "只读取评论 Outbox 的原事实装配，不注册执行监听器。"
  def comment_outbox!, do: :persistent_term.get(@comment_outbox)

  @doc "确认评论原事实装配已完成启动。"
  def comment_outbox_ready?, do: :persistent_term.get(@comment_outbox, nil) != nil

  @doc false
  def verify_source(registry, %GroupherServer.EventHub.Model.Event{} = record) do
    with {:ok, contract} <- event(registry, record.type, record.payload_version),
         {:ok, routes} <- routes(registry, contract),
         true <- routes == record.expected_routes do
      GroupherServer.EventHub.Persist.runtime_event(contract, record)
    else
      _ -> {:error, :invalid_source}
    end
  end

  @doc "读取停流后保留的 Post 首发证据，未装配执行监听器。"
  def verify_post_subscription_source(record) do
    @post_subscription_sources
    |> :persistent_term.get()
    |> Enum.find_value({:error, :invalid_source}, fn registry ->
      case verify_source(registry, record) do
        {:ok, _} = verified -> verified
        {:error, _} -> nil
      end
    end)
  end

  @doc "只读取 Ticket Outbox 取证装配，不注册执行监听器。"
  def ticket_outbox!, do: :persistent_term.get(@ticket_outbox)

  @doc "读取关注原事实的事务交付和 EventHub 交付装配。"
  def follow_basis!, do: :persistent_term.get(@follow_basis)

  @doc "只读取启动快照，离线检查命令须先执行静态装配。"
  def current!, do: :persistent_term.get(@snapshot)

  @doc "只返回当前构建已启用的完整装配，并区分已关闭与错误范围。"
  def live(scope) do
    registry = :persistent_term.get(@snapshot, nil)

    cond do
      not Map.has_key?(@scopes, scope) -> {:error, :unknown_event_hub_scope}
      is_nil(registry) -> {:error, :event_hub_not_started}
      scope not in registry.scopes -> {:error, :event_hub_disabled}
      true -> {:ok, registry}
    end
  end

  @doc false
  def validate(%{module: module, type: type}, payload) when module in @validator_modules do
    validate_declared(module, type, payload)
  end

  if @test_build do
    def validate(%{module: module, persistence: policy}, payload) do
      GroupherServer.Test.EventHub.FixtureDispatch.validate(module, policy.validator, payload)
    end
  else
    def validate(_, _), do: false
  end

  for module <- @validator_modules do
    defp validate_declared(unquote(module), type, payload) do
      unquote(module).__event_hub_validate__(type, payload)
    end
  end

  @doc "只接受明确列出的正式范围，拒绝未知值、重复值与隐式启用。"
  def release_options(env) do
    names = Map.new(Map.keys(@scopes), &{Atom.to_string(&1), &1})

    scopes =
      case Map.get(env, "EVENT_HUB_LIVE_SCOPES") do
        nil ->
          []

        value ->
          value
          |> String.split(",")
          |> Enum.map(fn name ->
            Map.get(names, name) || raise ArgumentError, "unknown live scope"
          end)
      end

    topics? =
      case Map.get(env, "EVENT_HUB_LIVE_TOPICS", "false") do
        "true" -> true
        "false" -> false
        _ -> raise ArgumentError, "invalid EVENT_HUB_LIVE_TOPICS"
      end

    recovery_seconds =
      case Map.get(env, "EVENT_HUB_POST_RECOVERY_SECONDS") do
        nil ->
          nil

        value ->
          case Integer.parse(value) do
            {seconds, ""} when seconds > 0 -> seconds
            _ -> raise ArgumentError, "invalid EVENT_HUB_POST_RECOVERY_SECONDS"
          end
      end

    check!(not topics? or :search in scopes, "topics require search")
    validate_options!(scopes, topics?, recovery_seconds)
  end

  defp options! do
    keys = ~w(EVENT_HUB_LIVE_SCOPES EVENT_HUB_LIVE_TOPICS EVENT_HUB_POST_RECOVERY_SECONDS)
    env = for key <- keys, value = System.get_env(key), into: %{}, do: {key, value}

    if @runtime_env == :prod or (@runtime_env == :dev and map_size(env) > 0) do
      release_options(env)
    else
      validate_options!(
        Application.get_env(:groupher_server, :event_hub_live_scopes, []),
        Application.get_env(:groupher_server, :event_hub_live_topics, false),
        Application.get_env(:groupher_server, :post_subscription_recovery_seconds)
      )
    end
  end

  defp validate_options!(scopes, topics?, recovery_seconds) do
    check!(is_list(scopes) and Enum.uniq(scopes) == scopes, "invalid live scopes")
    check!(scopes -- Map.keys(@scopes) == [], "unknown live scope")

    check!(
      is_nil(recovery_seconds) or
        (is_integer(recovery_seconds) and recovery_seconds > 0 and :post_subscriptions in scopes),
      "invalid post_subscription_recovery_seconds"
    )

    check!(
      is_boolean(topics?) and (not topics? or :post_subscriptions in scopes),
      "topics require post_subscriptions"
    )

    check!(
      :post_subscriptions not in scopes or :direct_mentions in scopes,
      "post_subscriptions requires direct_mentions"
    )

    {:ok, {Enum.sort(scopes), topics?, recovery_seconds}}
  end

  defp build! do
    {:ok, {scopes, topics?, recovery_seconds}} = options!()

    check!(
      Enum.all?(@modules, &(not declaration(&1).test_only)),
      "test-only default declaration"
    )

    version = Application.spec(:groupher_server, :vsn)
    modules = [__MODULE__ | @modules]
    hashes = Enum.map(modules, & &1.module_info(:md5))

    fingerprint =
      :crypto.hash(:sha256, :erlang.term_to_binary({hashes, scopes, topics?, recovery_seconds}))

    identity = %{
      instance: to_string(node()),
      build: "#{version}-#{Base.encode16(fingerprint, case: :lower)}"
    }

    read_registries =
      Enum.map([false, true], fn enabled ->
        assembled = assemble_scopes!([:post_subscriptions], identity, enabled)
        events = Map.take(assembled.events, [:post_first_visible, :subs_post_scan_page])
        listeners = assembled.listeners

        %{
          events: events,
          event_names: names(events),
          listeners: listeners,
          listener_names: names(listeners)
        }
      end)

    :persistent_term.put(@post_subscription_sources, read_registries)

    active = assemble_scopes!(scopes, identity, topics?)

    Map.merge(active, %{
      scopes: scopes,
      post_topics: topics?,
      post_recovery_seconds: recovery_seconds
    })
  end

  defp assemble_scopes!(scopes, identity, topics? \\ false) do
    selected = Enum.map(scopes, &Map.fetch!(@scopes, &1))
    modules = Enum.flat_map(selected, & &1.modules)
    execution = Enum.flat_map(selected, & &1.execution)
    unused = Enum.flat_map(selected, & &1.unused)
    derived = Enum.flat_map(selected, & &1.derived)

    if topics? do
      assemble!(modules, execution, unused, derived, identity)
    else
      assemble!(
        modules -- @topic_modules,
        Keyword.drop(execution, @topic_listeners),
        unused,
        Keyword.drop(derived, @topic_listeners),
        identity
      )
    end
  end

  @doc "检查命令和 CI 独立核对应用模块清单。"
  def check_declarations! do
    check_declarations!(
      Application.spec(:groupher_server, :modules),
      @declaration_modules
    )
  end

  def check_declarations!(available, registered) do
    declarations =
      Enum.filter(available, fn module ->
        Code.ensure_loaded!(module)
        function_exported?(module, :__event_hub__, 0) and not module.__event_hub__().test_only
      end)

    check!(
      Enum.sort(declarations) == Enum.sort(registered),
      "declaration mismatch: #{inspect(declarations -- registered)} / #{inspect(registered -- declarations)}"
    )

    {:ok, :checked}
  end

  if @test_build do
    @doc "显式装配隔离声明；不会加入应用默认路由。"
    def assemble_isolated!(modules, execution, unused, identity) do
      check!(Enum.all?(modules, &declaration(&1).test_only), "non-test declaration")
      assemble!(modules, execution, unused, [], identity)
    end
  else
    @doc "非测试构建拒绝独立装配。"
    def assemble_isolated!(_, _, _, _) do
      raise ArgumentError, "test-only assembly requires a test build"
    end
  end

  for module <- @declaration_modules do
    defp declaration(unquote(module)), do: unquote(module).__event_hub__()
  end

  if @test_build do
    defp declaration(module), do: GroupherServer.Test.EventHub.FixtureDispatch.declaration(module)
  else
    defp declaration(_), do: raise(ArgumentError, "unregistered event declaration")
  end

  @doc "核对装配、执行责任及已知派生关系。"
  def assemble!(registered, execution, unused, derived, identity) do
    check!(
      Enum.all?([identity.instance, identity.build], &(is_binary(&1) and String.trim(&1) != "")),
      "missing identity"
    )

    contracts = Enum.map(registered, &declaration/1)

    check!(
      @test_build or Enum.all?(contracts, &(not &1.test_only)),
      "test-only assembly requires a test build"
    )

    for %{module: module, listener: listener} <- contracts, listener != nil do
      callback =
        case listener.mode do
          :each -> {:handle, 2}
          :batch -> {:handle_batch, 1}
          :source_batch -> {:handle_source_batch, 1}
        end

      {name, arity} = callback
      check!(function_exported?(module, name, arity), "missing handler")

      check!(
        function_exported?(module, :merge_key, 1) == (listener.work == :progress),
        "invalid merge contract"
      )

      check!(
        function_exported?(module, :work_keys, 1) == listener.expanded,
        "invalid work contract"
      )
    end

    events =
      for contract <- contracts,
          event <- contract.events,
          do: {event.type, Map.put(event, :module, contract.module)}

    listeners =
      for %{listener: listener} <- contracts, listener != nil, do: {listener.key, listener}

    events = unique!(events)
    listeners = unique!(listeners)
    execution = unique!(execution)
    unused = unique!(unused)

    check!(
      MapSet.new(Map.keys(execution)) == MapSet.new(Map.keys(listeners)),
      "execution mismatch"
    )

    listeners =
      Map.new(listeners, fn {key, listener} ->
        check!(
          Enum.all?(listener.types, &Map.has_key?(events, &1)),
          "unknown listener type for #{key}"
        )

        {key, Map.put(listener, :execution, execution!(execution[key], listener))}
      end)

    events =
      Map.new(events, fn {type, event} ->
        keys = for {key, listener} <- listeners, type in listener.types, do: key

        if Enum.any?(keys, &(listeners[&1].mode == :source_batch)) do
          check!(length(keys) == 1 and is_nil(event.persistence), "invalid specialized source")
        end

        reason = unused[type]

        check!(
          if(keys == [],
            do: is_binary(reason) and String.trim(reason) != "",
            else: is_nil(reason)
          ),
          "invalid listener coverage for #{type}"
        )

        {type, Map.merge(event, %{listeners: Enum.sort(keys), unused_reason: reason})}
      end)

    check!(Map.keys(unused) -- Map.keys(events) == [], "unknown unused event")

    for {key, type} <- derived do
      check!(Map.has_key?(listeners, key) and Map.has_key?(events, type), "invalid derivation")
    end

    edges = for {key, type} <- derived, input <- listeners[key].types, do: {input, type}
    routes = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))

    cycles =
      for {input, output} <- edges,
          reaches?(routes, [output], input, MapSet.new()),
          do: {input, output}

    %{
      events: events,
      listeners: listeners,
      event_names: names(events),
      listener_names: names(listeners),
      identity: identity,
      derived: derived,
      cycles: Enum.sort(Enum.uniq(cycles))
    }
  end

  defp reaches?(_, [], _, _), do: false
  defp reaches?(_, [goal | _], goal, _), do: true

  defp reaches?(routes, [type | rest], goal, seen) do
    if MapSet.member?(seen, type) do
      reaches?(routes, rest, goal, seen)
    else
      reaches?(routes, Map.get(routes, type, []) ++ rest, goal, MapSet.put(seen, type))
    end
  end

  defp execution!(:interaction, %{mode: :source_batch}), do: :interaction
  defp execution!(_, %{mode: :source_batch}), do: raise(ArgumentError, "invalid source execution")
  defp execution!(:runner, _), do: :runner

  defp execution!(:external, %{work: :work_item, mode: :each, isolated: true}), do: :external

  defp execution!(:handoff, %{work: :work_item, module: module}) do
    check!(function_exported?(module, :verify_handoff, 2), "missing handoff verification")
    :handoff
  end

  defp execution!(:grouped, %{mode: :batch}), do: :grouped
  defp execution!(:interaction, _), do: :interaction
  defp execution!(_, _), do: raise(ArgumentError, "invalid execution")

  defp unique!(pairs) do
    index = Map.new(pairs)
    check!(map_size(index) == length(pairs), "duplicate registration")
    index
  end

  defp names(index), do: Map.new(index, fn {key, contract} -> {Atom.to_string(key), contract} end)

  defp check!(true, _), do: {:ok, :valid}
  defp check!(false, reason), do: raise(ArgumentError, reason)

  @doc "专用来源仅允许唯一的静态批量监听器，验证后无需逐项重新读取装配。"
  def source_contract(registry, type, version, module) do
    with {:ok, contract} <- event(registry, type, version),
         [key] <- contract.listeners,
         {:ok, %{module: ^module, execution: :interaction, mode: :source_batch}} <-
           listener(registry, key),
         {:ok, _} <- routes(registry, contract) do
      {:ok, contract}
    else
      _ -> {:error, :invalid_interaction_registry}
    end
  end

  @doc "查找事件及其去向，持久化类型使用字符串时只匹配已登记的名称。"
  def event(registry, type, version) do
    case lookup(registry.events, registry.event_names, type) do
      %{version: ^version} = contract -> {:ok, contract}
      nil -> {:error, :unknown_event}
      _ -> {:error, :unknown_version}
    end
  end

  def listener(registry, key) do
    case lookup(registry.listeners, registry.listener_names, key) do
      nil -> {:error, :unknown_listener}
      contract -> {:ok, contract}
    end
  end

  @doc "生成可持久化的静态路由快照，用于核对尚未交接的来源。"
  def routes(_, %{listeners: listeners}) when length(listeners) > 32 do
    {:error, :too_many_listeners}
  end

  def routes(registry, event) do
    Enum.reduce_while(event.listeners, {:ok, %{}}, fn key, {:ok, routes} ->
      case listener(registry, key) do
        {:ok, %{types: types} = listener} ->
          if event.type in types do
            route = %{
              "work" => Atom.to_string(listener.work),
              "mode" => Atom.to_string(listener.mode),
              "execution" => Atom.to_string(listener.execution)
            }

            route = if listener.expanded, do: Map.put(route, "expanded", true), else: route
            route = if listener.isolated, do: Map.put(route, "isolated", true), else: route
            {:cont, {:ok, Map.put(routes, Atom.to_string(key), route)}}
          else
            {:halt, {:error, :unknown_listener}}
          end

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, routes} when map_size(routes) > 0 ->
        bounded_routes(with_retention(event, %{"listeners" => routes}))

      {:ok, _} when is_binary(event.unused_reason) ->
        bounded_routes(with_retention(event, %{"unused_reason" => event.unused_reason}))

      {:ok, _} ->
        {:error, :unknown_listener}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp with_retention(%{persistence: %{retention: :managed}}, routes) do
    Map.put(routes, "retention", "managed")
  end

  defp with_retention(_, routes), do: routes

  defp bounded_routes(routes) do
    if byte_size(Map.get(routes, "unused_reason", "")) <= 16_384 and
         byte_size(Jason.encode!(routes)) <= 16_384 do
      {:ok, routes}
    else
      {:error, :routes_too_large}
    end
  end

  defp lookup(index, _, key) when is_atom(key), do: Map.get(index, key)
  defp lookup(_, names, key), do: Map.get(names, key)

  @doc "按当前实例、构建和路由过滤声明，返回字段名和执行责任。"
  def describe(registry, filters) do
    with true <-
           Enum.all?(
             [:instance, :build],
             &(Keyword.get(filters, &1, registry.identity[&1]) == registry.identity[&1])
           ),
         {:ok, event} <-
           selected(registry.events, registry.event_names, filters[:event], :unknown_event),
         {:ok, listener} <-
           selected(
             registry.listeners,
             registry.listener_names,
             filters[:listener],
             :unknown_listener
           ) do
      events =
        Enum.filter(Map.values(registry.events), fn entry ->
          (is_nil(event) or entry == event) and
            (is_nil(listener) or listener.key in entry.listeners)
        end)

      listeners =
        Enum.filter(Map.values(registry.listeners), fn entry ->
          (is_nil(listener) or entry == listener) and (is_nil(event) or event.type in entry.types)
        end)

      {:ok,
       %{
         identity: registry.identity,
         events: Enum.sort_by(events, & &1.type),
         listeners: Enum.sort_by(listeners, & &1.key),
         cycles: registry.cycles
       }}
    else
      false -> {:error, :identity_mismatch}
      error -> error
    end
  end

  defp selected(_, _, nil, _), do: {:ok, nil}

  defp selected(index, names, key, error) do
    case lookup(index, names, key) do
      nil -> {:error, error}
      value -> {:ok, value}
    end
  end
end
