/* NODO 1 · CENTRAL — datos de prueba del catálogo maestro */
USE CadenaCentral;
GO
SET NOCOUNT ON;

-- Identificadores fijos de sucursal: los usan los CHECK de fragmentación de cada nodo.
INSERT dbo.store (store_id, code, name, address, phone_number, email) VALUES
('00000000-0000-0000-0000-00000000000A', 'A', N'Sucursal A · Los Mochis', N'Blvd. Antonio Rosales 1200, Centro, Los Mochis, Sin.', '6688120000', 'sucursal.a@cadena.mx'),
('00000000-0000-0000-0000-00000000000B', 'B', N'Sucursal B · Culiacán',   N'Av. Álvaro Obregón 850, Centro, Culiacán, Sin.',      '6677150000', 'sucursal.b@cadena.mx');

INSERT dbo.supplier (name, phone_number, email) VALUES
(N'Distribuidora del Pacífico', '6688151010', 'ventas@dpacifico.mx'),
(N'Lácteos del Valle',          '6677142020', 'pedidos@lacteosvalle.mx'),
(N'Abarrotes Sinaloa',          '6688163030', 'contacto@abarrotessin.mx'),
(N'Limpieza Total',             '6677174040', 'ventas@limpiezatotal.mx'),
(N'Bebidas del Norte',          '6688185050', 'pedidos@bebidasnorte.mx');

DECLARE @p TABLE (sku VARCHAR(30), name NVARCHAR(150), supplier NVARCHAR(120), price DECIMAL(12,2));
INSERT @p VALUES
('ABR-001', N'Arroz 1 kg',                 N'Abarrotes Sinaloa',          32.50),
('ABR-002', N'Frijol azufrado 1 kg',       N'Abarrotes Sinaloa',          45.00),
('ABR-003', N'Aceite vegetal 900 ml',      N'Abarrotes Sinaloa',          48.90),
('ABR-004', N'Azúcar estándar 1 kg',       N'Abarrotes Sinaloa',          36.00),
('ABR-005', N'Harina de trigo 1 kg',       N'Distribuidora del Pacífico', 29.90),
('ABR-006', N'Atún en agua 140 g',         N'Distribuidora del Pacífico', 24.50),
('ABR-007', N'Café soluble 200 g',         N'Distribuidora del Pacífico', 119.00),
('ABR-008', N'Sopa de pasta 200 g',        N'Distribuidora del Pacífico', 12.00),
('LAC-001', N'Leche entera 1 L',           N'Lácteos del Valle',          28.50),
('LAC-002', N'Queso fresco 400 g',         N'Lácteos del Valle',          72.00),
('LAC-003', N'Yogur natural 1 kg',         N'Lácteos del Valle',          49.00),
('LAC-004', N'Mantequilla 90 g',           N'Lácteos del Valle',          27.00),
('LIM-001', N'Detergente en polvo 1 kg',   N'Limpieza Total',             54.00),
('LIM-002', N'Cloro 1 L',                  N'Limpieza Total',             21.50),
('LIM-003', N'Jabón de barra 400 g',       N'Limpieza Total',             25.00),
('LIM-004', N'Papel higiénico 4 rollos',   N'Limpieza Total',             39.90),
('BEB-001', N'Agua purificada 1.5 L',      N'Bebidas del Norte',          15.00),
('BEB-002', N'Refresco de cola 2 L',       N'Bebidas del Norte',          38.00),
('BEB-003', N'Jugo de naranja 1 L',        N'Bebidas del Norte',          33.00),
('BEB-004', N'Bebida isotónica 600 ml',    N'Bebidas del Norte',          22.00);
INSERT dbo.product (sku, name, supplier_id, price)
SELECT p.sku, p.name, s.supplier_id, p.price
FROM @p p JOIN dbo.supplier s ON s.name = p.supplier;

DECLARE @c TABLE (n INT IDENTITY, first_name NVARCHAR(80), last_name NVARCHAR(80), rfc VARCHAR(13), phone NVARCHAR(20));
INSERT @c (first_name, last_name, rfc, phone) VALUES
(N'Ana',      N'López Valdez',     'LOVA900312AB1', '6681000001'),
(N'Bruno',    N'García Ruiz',      'GARB880521CD2', '6681000002'),
(N'Carla',    N'Méndez Soto',      'MESC950707EF3', '6681000003'),
(N'Daniel',   N'Félix Armenta',    'FEAD870115GH4', '6681000004'),
(N'Elena',    N'Castro Inzunza',   'CAIE920930IJ5', '6681000005'),
(N'Fernando', N'Leyva Quintero',   'LEQF851204KL6', '6671000006'),
(N'Gabriela', N'Ochoa Rubio',      'OORG990218MN7', '6671000007'),
(N'Héctor',   N'Zazueta Beltrán',  'ZABH910611OP8', '6671000008'),
(N'Irma',     N'Valenzuela Cota',  'VACI930825QR9', '6671000009'),
(N'Jorge',    N'Sánchez Lugo',     'SALJ860403ST1', '6671000010'),
(N'Karla',    N'Rodríguez Peña',   NULL,            '6681000011'),
(N'Luis',     N'Montoya Gil',      NULL,            NULL),
(N'Mariana',  N'Torres Avilés',    'TOAM970117UV2', '6681000013'),
(N'Nicolás',  N'Urías Camacho',    'UICN890728WX3', '6671000014'),
(N'Olga',     N'Bojórquez Ríos',   'BORO940509YZ4', '6671000015');
DECLARE @nuevos TABLE (customer_id UNIQUEIDENTIFIER, rfc VARCHAR(13), first_name NVARCHAR(80), last_name NVARCHAR(80));
INSERT dbo.customer_general (first_name, last_name, rfc)
OUTPUT inserted.customer_id, inserted.rfc, inserted.first_name, inserted.last_name INTO @nuevos
SELECT first_name, last_name, rfc FROM @c ORDER BY n;
INSERT dbo.customer_contact (customer_id, phone_number, email)
SELECT n.customer_id, c.phone,
       CASE WHEN c.phone IS NULL THEN NULL ELSE CONCAT('cliente', c.n, '@correo.mx') END
FROM @nuevos n JOIN @c c ON c.first_name = n.first_name AND c.last_name = n.last_name;

-- Fragmento central de la fragmentación mixta: niveles de planeación por sucursal
INSERT dbo.stock_plan (store_id, product_id, min_stock, max_stock)
SELECT s.store_id, p.product_id,
       CASE WHEN p.sku LIKE 'BEB%' THEN 20 ELSE 10 END,
       CASE WHEN p.sku LIKE 'BEB%' THEN 120 ELSE 60 END
FROM dbo.store s CROSS JOIN dbo.product p;

SELECT 'store' tabla, COUNT(*) filas FROM dbo.store UNION ALL
SELECT 'supplier', COUNT(*) FROM dbo.supplier UNION ALL
SELECT 'product', COUNT(*) FROM dbo.product UNION ALL
SELECT 'customer_general', COUNT(*) FROM dbo.customer_general UNION ALL
SELECT 'customer_contact', COUNT(*) FROM dbo.customer_contact UNION ALL
SELECT 'stock_plan', COUNT(*) FROM dbo.stock_plan;
GO
