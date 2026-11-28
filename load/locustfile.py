import os
from uuid import uuid4

from locust import HttpUser, between, task


class Shopper(HttpUser):
    host = os.getenv("TARGET_HOST")
    wait_time = between(0.25, 1.0)

    def on_start(self):
        self.pending = None
        self.headers = {"x-lab-key": os.getenv("LAB_WRITE_KEY", "")}

    @task(9)
    def browse(self):
        self.client.get("/api/catalog", name="Browse catalog")

    @task(1)
    def checkout(self):
        if self.pending is None:
            self.pending = {"id": str(uuid4()), "sku": "field-headphones", "quantity": 1}

        with self.client.post(
            "/api/orders", json=self.pending, headers=self.headers,
            name="Place test order", catch_response=True, timeout=12,
        ) as response:
            try:
                order = response.json().get("order", {})
            except (ValueError, AttributeError):
                order = {}
            if response.status_code in (200, 201) and order.get("id") == self.pending["id"]:
                response.success()
                self.pending = None
            else:
                response.failure("Checkout HTTP " + str(response.status_code))
                if 400 <= response.status_code < 500:
                    self.pending = None
