defmodule GroupherServer.CMS.Gate.PassportAccess.ErrorCat do
  @moduledoc """
  CMS passport and role-management error catalog.

  Passport operation -> catalog reason -> stable protocol error.
  """

  use GroupherServer.ErrorCat, namespace: {:cms, :passport}

  error(:passport, code: 4351)
  error(:unknown_action, code: 4352)
  error(:permission_denied, code: 4353)
  error(:unknown_passport_action, code: 4354)
  error(:review_permission_denied, code: 4355)
  error(:invalid_passport_shape, code: 4356)
  error(:community_required, code: 4357)
  error(:unknown_role, code: 4358)
  error(:permission_dependency_missing, code: 4359)
  error(:permission_revision_conflict, code: 4360)
  error(:credential_not_found, code: 4361)
  error(:credential_conflict, code: 4362)
  error(:credential_invalid, code: 4363)
end
