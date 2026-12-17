from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from common.models import Org, Profile, User


TEST_EMAIL = "fake.email@fake.domain"
TEST_ORG = "Example Lab Workspace"


class Command(BaseCommand):
    help = "Create the single fictional administrator used by the offline test lab."

    @transaction.atomic
    def handle(self, *args, **options):
        if not (
            settings.DEBUG
            and settings.IS_DEV_ENV
            and settings.MAGIC_LINK_DEV_BYPASS
            and TEST_EMAIL in settings.MAGIC_LINK_DEV_BYPASS_EMAILS
        ):
            raise CommandError(
                "Refusing to seed: development mode and the test sign-in allowlist "
                "must include fake.email@fake.domain."
            )

        # This command is intentionally additive and safe to rerun. The lab reset
        # itself is an explicit, separate `manage.py reset_test_lab --yes` operation.
        user, created = User.objects.get_or_create(
            email=TEST_EMAIL,
            defaults={
                "name": "Test User",
                "is_active": True,
                "is_staff": False,
                "is_superuser": False,
            },
        )
        user.name = "Test User"
        user.is_active = True
        user.is_staff = False
        user.is_superuser = False
        user.set_unusable_password()
        user.save(
            update_fields=[
                "name",
                "is_active",
                "is_staff",
                "is_superuser",
                "password",
            ]
        )

        org, _ = Org.objects.get_or_create(
            name=TEST_ORG,
            defaults={"is_active": True},
        )
        org.is_active = True
        org.save(update_fields=["is_active"])

        profile, _ = Profile.objects.get_or_create(
            user=user,
            org=org,
            defaults={"role": "ADMIN", "is_active": True},
        )
        profile.role = "ADMIN"
        profile.is_active = True
        profile.save(update_fields=["role", "is_active", "is_organization_admin"])

        state = "created" if created else "verified"
        self.stdout.write(
            self.style.SUCCESS(
                f"Test lab account {state}: {TEST_EMAIL} ({TEST_ORG})."
            )
        )
