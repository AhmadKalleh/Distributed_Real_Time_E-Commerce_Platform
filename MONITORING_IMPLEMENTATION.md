# شرح تنفيذ المراقبة والرصد

## شو اتضاف؟

تم تجهيز مكوّنات المراقبة ضمن مشروعي Laravel وInventory Service، وربط Prometheus وGrafana مع Docker Compose.

### Laravel وEmail Worker

- Middleware عام يولّد Correlation ID بصيغة UUID للطلبات، أو يقبل UUID صالحًا من ترويسة `X-Correlation-ID`.
- يعيد Laravel نفس المعرّف في ترويسة الاستجابة، ويرسله مع استدعاءات gRPC ورسائل RabbitMQ.
- مسار `/metrics` يعرض عدّادات الطلبات HTTP ومدد الاستجابة، مع التصنيف حسب الطريقة وحالة الاستجابة.
- تُحفظ بيانات Laravel metrics في `storage/app/monitoring/metrics.json`. مجلد التخزين هذا مشترك بين نسخ API وEmail Worker بواسطة Docker volume.
- رسائل RabbitMQ تحتفظ بمعرّف الارتباط في `correlation_id` ضمن application headers؛ المستهلك يضيفه إلى سياق السجلات ويحافظ عليه عند إعادة المحاولة.
- يسجّل Email Worker عدد الرسائل التي عالجها أو فشل فيها أو تعذّر تحليلها.
- إعدادات Monolog تنتج سجلات JSON فيها الوقت والمستوى والخدمة والرسالة وCorrelation ID، مع تنقية حقول وقيم الاعتماديات الحساسة.

### Inventory Service

- ترويسة gRPC الواردة `x-correlation-id` تُستخدم في سجلات الخدمة؛ إذا لم تصل قيمة UUID صالحة، تُنشأ قيمة جديدة.
- تُقاس طلبات gRPC ومددها وأخطاؤها حسب اسم العملية.
- endpoint المقاييس هو `http://localhost:9102/metrics`.
- سجلات الخدمة بصيغة JSON، ولا تتضمن تفاصيل الاستثناء الخام التي قد تكشف بيانات حساسة.

### Prometheus وGrafana والتنبيهات

- Prometheus يجمع مقاييس نسخ Laravel الثلاث، وInventory Service، وRabbitMQ.
- RabbitMQ يُشغّل إضافة Prometheus، وتُجمع مقاييس طوابير الرسائل والمستهلكين.
- Grafana مُعدّ مسبقًا بمصدر بيانات Prometheus ولوحة تعرض معدل طلبات API، أخطاء 5xx، زمن الاستجابة، أحجام الطوابير، صحة الخدمات، وقياسات gRPC ونشاط Email Worker.
- قواعد التنبيه تشمل:
  - إجمالي الرسائل الجاهزة في الطوابير يتجاوز 100 لمدة دقيقة.
  - معدل استجابات API من نوع 5xx يتجاوز 5% لمدة خمس دقائق.
  - تعذّر الوصول إلى API أو Inventory أو RabbitMQ لمدة دقيقة.
  - عدم وجود مستهلك على طابور `notification.email` لمدة دقيقة.

## الملفات

### ملفات Laravel المعدّلة

- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Http/Kernel.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/config/logging.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Shared/Infrastructure/Messaging/RabbitMqPublisher.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Shared/Infrastructure/Messaging/RabbitMqConsumer.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Modules/Orders/Infrastructure/Grpc/InventoryGrpcClient.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Modules/Notifications/Presentation/Console/ConsumeEmailNotifications.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/docker-compose.yml`

### ملفات Laravel الجديدة

- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Http/Middleware/CorrelationIdMiddleware.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Http/Middleware/MetricsMiddleware.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/app/Services/Monitoring/MetricsService.php`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/monitoring/prometheus/prometheus.yml`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/monitoring/prometheus/alerts.yml`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/monitoring/grafana/provisioning/datasources/prometheus.yml`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/monitoring/grafana/provisioning/dashboards/provider.yml`
- `Distributed_Real_Time_E-Commerce_Platform_Node_1/monitoring/grafana/dashboards/ecommerce-overview.json`

### ملفات Inventory المعدّلة والجديدة

- المعدّلة: `Distributed_Real_Time_E-Commerce_Platform_Node_2/docker-compose.yml`، `src/server.js`، و`src/inventory-service.js`.
- الجديدة: `Distributed_Real_Time_E-Commerce_Platform_Node_2/monitoring/metrics.js`، `middleware/correlation-id.js`، و`logging/logger.js`.

لم تُضف أي مكتبات أو dependencies جديدة.

### تصحيح مطلوب لبناء Laravel

أثناء البناء ظهر أن أسماء ثلاثة ملفات Catalog لا تطابق حالة الأحرف في أسماء الأصناف ضمن بيئة Linux. أُعيدت تسميتها فقط دون تغيير محتواها:

- `Productcacheobserver.php` إلى `ProductCacheObserver.php`
- `Categorycacheobserver.php` إلى `CategoryCacheObserver.php`
- `Catalogcachekeys.php` إلى `CatalogCacheKeys.php`

## التشغيل

من جذر المستودع، شغّل Inventory أولًا، ثم Laravel مع Prometheus وGrafana:

```powershell
docker compose -f .\Distributed_Real_Time_E-Commerce_Platform_Node_2\docker-compose.yml up -d --build
docker compose -f .\Distributed_Real_Time_E-Commerce_Platform_Node_1\docker-compose.yml up -d --build
```

- Grafana: `http://localhost:3000`
- Prometheus: `http://localhost:9090`
- مقاييس Laravel: `http://localhost:8080/metrics`
- مقاييس Inventory: `http://localhost:9102/metrics`
- مقاييس RabbitMQ: يجمعها Prometheus داخليًا من المنفذ `15692`.

لإيقاف المشروعين، نفّذ `docker compose down` من مجلد كل مشروع. لا تستخدم `-v` إذا كنت تريد الإبقاء على بيانات Docker volumes.

## حالة الاختبار

نجح بناء صورة `inventory` في مشروع Node_2، ونجح بناء صور `app1` و`app2` و`app3` و`worker-email` و`relay` في مشروع Laravel بعد تصحيح حالة الأحرف في أسماء ملفات Catalog.

تم تشغيل MySQL وInventory وRedis وRabbitMQ وMailpit وNginx وPrometheus وGrafana وEmail Worker وRelay و`app3`. فحوصات HTTP أعادت 200 لـInventory metrics وLaravel metrics وGrafana health وPrometheus health، كما ظهرت أهداف Inventory وRabbitMQ و`app3` بحالة `up` في Prometheus، وحُمّلت قواعد التنبيه الأربع.

بقيت ثلاث حاويات غير مستقرة أو غير متاحة:

- `app1` و`app2` يعيدان التشغيل لأن Laravel لا يجد جدول `users` عبر اتصال القراءة على MySQL Replica. حالة migrations على Primary كانت مكتملة، لكن اتصال القراءة في Laravel لم يُظهر جداول. لم أغيّر إعدادات replication.
- Soketi لم يبدأ؛ Quay أعاد `403 Forbidden` عند تنزيل الصورة، وكذلك عند تجربة وسم ثابت للصورة. لم أغيّر مصدر الصورة في Compose.
- لم يُجر اختبار فعلي لعرض لوحة Grafana أو إطلاق التنبيهات، رغم أن الخدمة وقواعد التنبيه تعملان.

لجعل كل الخدمات مستقرة، يلزم إصلاح مزامنة MySQL Replica واستخدام مصدر صورة Soketi يمكن الوصول إليه.
