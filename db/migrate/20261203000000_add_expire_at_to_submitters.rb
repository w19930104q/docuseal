class AddExpireAtToSubmitters < ActiveRecord::Migration[7.1]
  def change
    add_column :submitters, :expire_at, :datetime
  end
end
