defmodule GroupherServer.CMS.Gate.Access.Policy.Application do
  @moduledoc """
  Admission rules for the Community Application aggregate.

      Command -> Application Gate -> applicant/reviewer policy -> allowed or denial
  """

  alias GroupherServer.{Accounts, CMS}
  alias GroupherServer.Passport.GateAction, as: Action
  alias Accounts.Model.User
  alias CMS.Communities.ErrorCat
  alias CMS.Model.CommunityApplication
  alias GroupherServer.CMS.Gate.PassportAccess, as: Passport

  @doc "Checks a user or reviewer action against a canonical application."
  def check_access(%User{id: user_id}, :application_cancel, %CommunityApplication{
        user_id: user_id
      }) do
    {:ok, :pass}
  end

  def check_access(actor, action, %CommunityApplication{})
      when action in [
             :application_review,
             :application_approve,
             :application_reject,
             :application_retry_creation,
             :application_retry_setup
           ] do
    passport_action = passport_action(action)

    case Passport.check(actor, passport_action, %{}) do
      {:ok, true} -> {:ok, :pass}
      _ -> {:error, ErrorCat.review_permission_denied()}
    end
  end

  def check_access(_actor, _action, _application) do
    {:error, ErrorCat.application_not_found()}
  end

  defp passport_action(:application_review) do
    Action.community_application_review()
  end

  defp passport_action(:application_approve) do
    Action.community_application_approve()
  end

  defp passport_action(:application_reject) do
    Action.community_application_reject()
  end

  defp passport_action(:application_retry_creation) do
    Action.community_application_retry_creation()
  end

  defp passport_action(:application_retry_setup) do
    Action.community_application_retry_setup()
  end
end
