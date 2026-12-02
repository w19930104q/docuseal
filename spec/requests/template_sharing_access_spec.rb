# frozen_string_literal: true

describe 'Template Sharing Access Control' do
  let(:author_account) { create(:account) }
  let(:author) { create(:user, account: author_account) }
  let(:folder) { create(:template_folder, account: author_account, author:) }

  let(:team_account) { create(:account) }
  let(:team_member) { create(:user, account: team_account) }

  let(:other_account) { create(:account) }
  let(:other_member) { create(:user, account: other_account) }

  let(:template) do
    create(:template, account: author_account, author:, folder:)
  end

  let(:team_linked_account) do
    AccountLinkedAccount.create!(
      account: author_account,
      linked_account: team_account,
      account_type: :testing
    )
  end

  let(:other_linked_account) do
    AccountLinkedAccount.create!(
      account: author_account,
      linked_account: other_account,
      account_type: :testing
    )
  end

  let(:template_sharing) do
    TemplateSharing.create!(
      template:,
      account: team_account,
      ability: :manage
    )
  end

  before do
    SearchEntries.reindex_all
  end

  def enable_shared_link
    template.update!(shared_link: true)
  end

  def disable_shared_link
    template.update!(shared_link: false)
  end

  def start_form_path_for(template)
    "/d/#{template.slug}"
  end

  context 'when team member still has active sharing' do
    before do
      team_linked_account
      template_sharing
    end

    it 'current member can access template detail via API' do
      get "/api/templates/#{template.id}", headers: api_headers(team_member)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body['id']).to eq(template.id)
    end

    it 'current member can access template detail page' do
      get template_path(template), headers: auth_headers(team_member)

      expect(response).to have_http_status(:ok)
    end

    it 'anonymous cannot access start form when shared_link is off' do
      disable_shared_link

      get start_form_path_for(template)

      expect(response).to have_http_status(:not_found)
    end

    it 'anonymous can access start form when shared_link is on' do
      enable_shared_link

      get start_form_path_for(template)

      expect(response).to have_http_status(:ok)
    end
  end

  context 'when team sharing is removed (old member)' do
    before do
      team_linked_account
      template_sharing
      template_sharing.destroy!
    end

    it 'old member cannot access template detail via API' do
      get "/api/templates/#{template.id}", headers: api_headers(team_member)

      expect(response).to have_http_status(:forbidden)
    end

    it 'old member cannot access template detail page' do
      get template_path(template), headers: auth_headers(team_member)

      expect(response).to redirect_to(root_path)
    end

    it 'anonymous can still access start form when shared_link is on' do
      enable_shared_link

      get start_form_path_for(template)

      expect(response).to have_http_status(:ok)
    end
  end

  context 'when linked account relationship is destroyed' do
    before do
      team_linked_account
      template_sharing
      team_linked_account.destroy!
    end

    it 'former linked member cannot access template detail via API' do
      get "/api/templates/#{template.id}", headers: api_headers(team_member)

      expect(response).to have_http_status(:forbidden)
    end

    it 'former linked member cannot access template detail page' do
      get template_path(template), headers: auth_headers(team_member)

      expect(response).to redirect_to(root_path)
    end

    it 'shared templates list excludes the template' do
      get '/api/templates', params: { shared: true }, headers: api_headers(team_member)

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body['data'].map { |t| t['id'] }
      expect(ids).not_to include(template.id)
    end
  end

  context 'when accessed by anonymous user' do
    before do
      team_linked_account
      template_sharing
    end

    it 'anonymous cannot access template detail page' do
      get template_path(template)

      expect(response).to redirect_to(new_user_session_path)
    end

    it 'anonymous cannot access API' do
      get "/api/templates/#{template.id}"

      expect(response).to have_http_status(:unauthorized)
    end

    it 'anonymous can access start form when shared_link is on' do
      enable_shared_link

      get start_form_path_for(template)

      expect(response).to have_http_status(:ok)
    end

    it 'anonymous cannot access start form when shared_link is off' do
      disable_shared_link

      get start_form_path_for(template)

      expect(response).to have_http_status(:not_found)
    end
  end

  context 'when another account is linked but not shared with' do
    before do
      team_linked_account
      other_linked_account
      template_sharing
    end

    it 'other linked member cannot access template detail via API' do
      get "/api/templates/#{template.id}", headers: api_headers(other_member)

      expect(response).to have_http_status(:forbidden)
    end

    it 'other linked member cannot access template detail page' do
      get template_path(template), headers: auth_headers(other_member)

      expect(response).to redirect_to(root_path)
    end
  end

  def auth_headers(user)
    sign_in(user)
    {}
  end

  def api_headers(user)
    { 'x-auth-token': user.access_token.token }
  end
end
