"""Optional daily DeepSeek peak counters. No timestamps or historical inference."""
import sqlalchemy as sa
from alembic import op

revision = "ab2612260001"
down_revision = "e5a8c19d2f04"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("daily_usage", sa.Column("deepseek_peak", sa.JSON(none_as_null=True), nullable=True))


def downgrade():
    op.drop_column("daily_usage", "deepseek_peak")
