# syntax=docker/dockerfile:1

###############################################################################
# Build stage - compila o jar com o Maven Wrapper do projeto
###############################################################################
FROM eclipse-temurin:21-jdk-jammy AS build
WORKDIR /workspace

# Copia primeiro o que define as dependencias para aproveitar o cache de layers:
# enquanto o pom.xml nao mudar, esta layer de dependencias e reutilizada.
COPY .mvn/ .mvn/
COPY mvnw pom.xml ./
RUN chmod +x mvnw && ./mvnw -B -ntp dependency:go-offline

# Agora o codigo. Pulamos os testes aqui porque eles rodam no CI (GitHub Actions).
COPY src ./src
RUN ./mvnw -B -ntp clean package -DskipTests

###############################################################################
# Runtime stage - imagem final pequena, so com a JRE
###############################################################################
FROM eclipse-temurin:21-jre-alpine AS runtime
WORKDIR /app

# Principio do menor privilegio: a aplicacao NAO roda como root.
# No Alpine usamos addgroup/adduser do busybox.
RUN addgroup -S spring && adduser -S -G spring -h /app spring

# So o jar executavel (o glob nao pega o *.jar.original).
COPY --from=build /workspace/target/*.jar app.jar
RUN chown spring:spring app.jar
USER spring

# JVM ciente de container: usa ate 75% da RAM disponivel no limite do container.
# Sobrescreva JAVA_OPTS em runtime se precisar.
ENV JAVA_OPTS="-XX:MaxRAMPercentage=75.0"
EXPOSE 8080

# Healthcheck no Actuator usando o wget do busybox (sem instalar curl).
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
  CMD wget -q -O /dev/null http://localhost:8080/actuator/health || exit 1

# 'exec' faz o java virar PID 1 e receber SIGTERM (shutdown gracioso do Spring).
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar app.jar"]
