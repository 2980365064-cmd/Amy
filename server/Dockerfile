FROM node:22-slim AS node

FROM python:3.12-slim
# Node + mkbook：把客户沟通纪要编成书架上的书
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
 && npm install -g --registry=https://registry.npmmirror.com fancy-book-maker@1.1.7 \
 && npm cache clean --force
WORKDIR /srv
COPY requirements.txt .
RUN pip install --no-cache-dir -i https://mirrors.aliyun.com/pypi/simple/ -r requirements.txt
COPY app ./app
RUN useradd -u 1000 -m amy && mkdir -p /data && chown amy /data
USER amy
ENV AMY_DATA_DIR=/data
EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--forwarded-allow-ips", "*"]
