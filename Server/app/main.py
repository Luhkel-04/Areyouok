from fastapi import FastAPI

SERVICE_NAME = "areyouok-agent"
SERVICE_VERSION = "0.1.0"


def create_app() -> FastAPI:
    application = FastAPI(title=SERVICE_NAME, version=SERVICE_VERSION)

    @application.get("/health")
    def health() -> dict[str, str]:
        return {
            "status": "ok",
            "service": SERVICE_NAME,
            "version": SERVICE_VERSION,
        }

    return application


app = create_app()
