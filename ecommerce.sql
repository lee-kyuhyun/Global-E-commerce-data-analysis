CREATE TABLE ecommerce_nov (
    event_time TIMESTAMP,       -- 고객이 행동을 한 정확한 시간 (예: 2019-10-01 00:00:00 UTC)
    event_type VARCHAR(20),     -- 행동의 종류 (view: 조회, cart: 장바구니 담기, purchase: 구매)
    product_id BIGINT,          -- 상품의 고유 식별 ID
    category_id BIGINT,         -- 카테고리의 고유 식별 ID
    category_code VARCHAR(100), -- 카테고리의 상세 분류명 (예: electronics.smartphone)
    brand VARCHAR(50),          -- 상품의 브랜드명
    price NUMERIC(10, 2),       -- 상품의 가격 (소수점 아래 2자리까지 정확히 보존하기 위해 NUMERIC 사용)
    user_id BIGINT,             -- 고객의 고유 식별 ID
    user_session VARCHAR(100)   -- 고객이 접속 유지 중인 세션 ID (퍼널 분석 시 핵심 키로 활용)
);


COPY ecommerce_oct FROM 'C:\data\kaggle\ecomerce\2019-Nov.csv'
WITH (FORMAT csv, HEADER true, DELIMITER ',');

SELECT COUNT(*) AS total_row_count FROM ecommerce_behavior;

SELECT 
    COUNT(*) - COUNT(event_type) AS missing_event_type,
    COUNT(*) - COUNT(product_id) AS missing_product_id,
    COUNT(*) - COUNT(category_code) AS missing_category_code,
    COUNT(*) - COUNT(user_id) AS missing_user_id,
    COUNT(*) - COUNT(user_session) AS missing_user_session,
    COUNT(*) - COUNT(brand) AS missing_brand
FROM ecommerce_behavior;

CREATE OR REPLACE VIEW v_ecommerce_behavior AS
SELECT
	-- 기존 UTC 기준의 event_time에 4시간을 더하여 중동 시간(UTC+4)으로 일괄 변환
    event_time + INTERVAL '4 hours' AS event_time,
    event_type,
    product_id,
    category_id,
    COALESCE(category_code, 'Unassigned') AS category_code, 
    COALESCE(brand, 'Unknown') AS brand,
    price,
    user_id,
    user_session
FROM ecommerce_behavior
WHERE user_session IS NOT NULL;

SELECT 
    COUNT(*) - COUNT(event_type) AS missing_event_type,
    COUNT(*) - COUNT(product_id) AS missing_product_id,
    COUNT(*) - COUNT(category_code) AS missing_category_code,
    COUNT(*) - COUNT(user_id) AS missing_user_id,
    COUNT(*) - COUNT(user_session) AS missing_user_session,
    COUNT(*) - COUNT(price) AS missing_price,
    COUNT(*) - COUNT(brand) AS missing_brand,
    COUNT(*) - COUNT(event_time) AS missing_event_time
FROM v_ecommerce_behavior;

-------------------------------------------------------------------
-- 데이터 형태
SELECT *
FROM v_ecommerce_behavior veb 
LIMIT 100;
-------------------------------------------------------------------
-- 1. 거시적 비즈니스 살피기
-- 1-1. 일별/시간대별/요일별 사용자 트래픽 추이
DROP TABLE IF EXISTS mart_hourly_user_traffic;
-- 시간별 사용자 데이터 마트 생성
CREATE TABLE ma rt_hourly_user_traffic AS
WITH session_first_event AS (
    SELECT 
        user_session,
        MIN(event_time) AS start_time -- 해당 세션에서 가장 먼저 발생한 로그의 시간만 추출
    FROM v_ecommerce_behavior 
    GROUP BY user_session
),
hourly_session_cnt AS (
    SELECT 
        DATE_TRUNC('hour', start_time) AS event_time, 
        COUNT(user_session) AS session_cnt 
    FROM session_first_event 
    GROUP BY 1
),
hourly_event_cnt AS (
    SELECT 
        DATE_TRUNC('hour', event_time) AS event_time, 
        COUNT(DISTINCT user_id) AS hau, 
        COUNT(*) AS event_cnt 
    FROM v_ecommerce_behavior 
    GROUP BY 1
)
SELECT 
    e.event_time, 
    e.hau, 
    COALESCE(s.session_cnt, 0) AS session_cnt, -- 결측치 방지
    e.event_cnt 
FROM hourly_event_cnt e
LEFT JOIN hourly_session_cnt s ON e.event_time = s.event_time;




-- 일별 사용자 데이터 마트 생성
CREATE TABLE mart_daily_user_traffic AS
-- 세션의 최초 시작 시간 구하기
WITH session_first_event AS (
    SELECT 
        user_session, 
        MIN(event_time) AS start_time -- 가장 먼저 발생한 로그의 시간만 추출
    FROM v_ecommerce_behavior 
    GROUP BY user_session
),
-- 세션 시작 시간을 기준으로 일별 '방문 수(Session)' 집계
daily_session_cnt AS (
    SELECT 
        DATE_TRUNC('day', start_time) AS event_date, 
        COUNT(user_session) AS session_cnt 
    FROM session_first_event 
    GROUP BY 1
),
-- 실제 행동 시간을 기준으로 '유저 수(DAU)'와 '이벤트 수' 집계
daily_event_cnt AS (
    SELECT 
        DATE_TRUNC('day', event_time) AS event_date, 
        COUNT(DISTINCT user_id) AS dau, 
        COUNT(*) AS event_cnt 
    FROM v_ecommerce_behavior 
    GROUP BY 1
)
-- 두 집계 결과를 결합하여 최종 테이블 저장
SELECT 
    e.event_date, 
    e.dau, 
    COALESCE(s.session_cnt, 0) AS session_cnt, 
    e.event_cnt 
FROM daily_event_cnt e
-- 날짜 컬럼을 기준으로 두 데이터를 병합하여 최종 마트 생성
LEFT JOIN daily_session_cnt s ON e.event_date = s.event_date;

SELECT *
FROM mart_hourly_user_traffic;

SELECT *
FROM mart_daily_user_traffic;
-------------------------------------------------------------------

-- 1-2. 일별/월별 매출 트렌드
DROP TABLE IF EXISTS mart_daily_revenue;

CREATE TABLE mart_daily_revenue AS 
WITH daily_revenue AS (
	SELECT
		DATE_TRUNC('day', veb.event_time) AS event_date,
		SUM(veb.price) AS daily_revenue,
		COUNT(DISTINCT veb.user_id) AS daily_pu,
		COUNT(*) AS daily_order_cnt
	FROM v_ecommerce_behavior veb
	WHERE veb.event_type = 'purchase'
	GROUP BY 1
)
SELECT
	mdut.event_date,
	COALESCE(dr.daily_revenue, 0) AS daily_revenue,
	COALESCE(dr.daily_pu, 0) AS daily_pu,
	COALESCE(dr.daily_order_cnt, 0) AS daily_order_cnt,
	mdut.dau
FROM mart_daily_user_traffic mdut
LEFT JOIN daily_revenue dr ON mdut.event_date = dr.event_date; 

SELECT *
FROM mart_daily_revenue mdr
ORDER BY mdr.event_date ASC;
-------------------------------------------------------------------


-- 1-3. 주력 상품 & 카테고리 추출
DROP TABLE IF EXISTS mart_product_summary;

CREATE TABLE mart_product_summary AS
SELECT
	product_id,
	brand,
	SPLIT_PART(category_code, '.', 1) AS category_depth1,
	CASE 
        WHEN category_code = 'Unassigned' THEN 'Unassigned'
        ELSE SPLIT_PART(category_code, '.', 2) 
    END AS category_depth2,
	COUNT(CASE WHEN event_type = 'view' THEN 1 END) AS view_cnt,
	COUNT(CASE WHEN event_type = 'cart' THEN 1 END) AS cart_cnt,
	COUNT(CASE WHEN event_type = 'purchase' THEN 1 END) AS purchase_cnt,
	SUM(CASE WHEN event_type = 'purchase' THEN price ELSE 0 END) AS product_revenue
FROM v_ecommerce_behavior veb
WHERE product_id IS NOT NULL
GROUP BY 1, 2, 3, 4;

SELECT *
FROM mart_product_summary;
-------------------------------------------------------------------


-- 2. 유저 행동 및 UI/UX 효율성 진단
DROP TABLE IF EXISTS mart_session_summary;

CREATE TABLE mart_session_summary AS 
SELECT
	user_session,
	MAX(user_id) AS user_id,
	DATE(MIN(event_time)) AS session_date,
	MIN(event_time) AS session_start_time,
	MAX(event_time) AS session_end_time,
	COUNT(event_time) AS total_event_cnt,
	CASE WHEN COUNT(event_time) = 1 THEN 1 ELSE 0 END AS is_bounce,
	COUNT(CASE WHEN event_type = 'view' THEN 1 END) AS view_cnt,
	COUNT(CASE WHEN event_type = 'cart' THEN 1 END) AS cart_cnt,
	COUNT(CASE WHEN event_type = 'purchase' THEN 1 END) AS purchase_cnt,
	MIN(CASE WHEN event_type = 'view' THEN event_time END) AS first_view_time,
	MIN(CASE WHEN event_type = 'cart' THEN event_time END) AS first_cart_time,
	MIN(CASE WHEN event_type = 'purchase' THEN event_time END) AS first_purchase_time
FROM v_ecommerce_behavior veb
WHERE user_session IS NOT NULL 
GROUP BY user_session;

-- 10월
SELECT *
FROM mart_session_summary
WHERE session_date >= '2019-10-01 00:00:00' 
  AND session_date < '2019-11-01 00:00:00';

SELECT COUNT(*) AS count
FROM mart_session_summary
WHERE session_date >= '2019-10-01 00:00:00' 
  AND session_date < '2019-11-01 00:00:00'
  AND view_cnt = 0 AND cart_cnt >= 1;

-- 11월
SELECT *
FROM mart_session_summary
WHERE session_date >= '2019-11-01 00:00:00' 
  AND session_date < '2019-12-01 00:00:00';


-- 구매소요시간
SELECT 
    user_id,
    user_session,
    session_date,
    -- 세션 시작부터 첫 결제까지 걸린 시간을 '분' 단위로 계산
    ROUND(EXTRACT(EPOCH FROM (first_purchase_time - session_start_time)) / 60) AS session_impulse_min,
    -- 프로모션 날짜(11/16, 17) 여부 플래그
    CASE 
        WHEN session_date IN ('2019-11-16', '2019-11-17') THEN '프로모션 결제'
        ELSE '일반 결제'
    END AS session_group
FROM mart_session_summary
WHERE first_purchase_time IS NOT NULL; -- 결제가 일어난 세션만 추출

-------------------------------------------------------------------



-- 3. 고객 충성도 및 세분화 (뿌리 파악하기)
DROP TABLE IF EXISTS mart_customer_segment;

CREATE TABLE mart_customer_segment AS 
WITH user_raw_activity AS(
	-- 1. 유저별 타임스탬프 및 행동 집계
	SELECT
		user_id,
		MIN(DATE(event_time)) AS first_event_date,
		MAX(DATE(event_time)) AS last_visit_date,
		-- 결제 금액 및 건수
		SUM(CASE WHEN event_type='purchase' THEN price ELSE 0 END) AS total_monetary,
		COUNT(CASE WHEN event_type='purchase' THEN 1 END) AS total_purchase_cnt,
		-- 메인 기기를 최초로 구매한 시간
		MIN(CASE WHEN event_type='purchase'
				AND (
					category_code LIKE '%smartphone%' OR 
                     category_code LIKE '%notebook%' OR 
                     category_code LIKE '%desktop%' OR
                     category_code LIKE '%video.tv%' OR
                     category_code LIKE '%refrigerators%' OR
                     category_code LIKE '%washer%' OR
                     category_code LIKE '%tools.drill%'	
				)
				THEN event_time END) AS first_main_purchase_time,
		-- 서브 기기를 최종으로 구매한 시간
		MAX(CASE WHEN event_type = 'purchase'
				AND (
					category_code LIKE '%clocks%' OR 
                     category_code LIKE '%headphone%' OR 
                     category_code LIKE '%tablet%' OR
                     category_code LIKE '%peripherals%' OR
                     category_code LIKE '%subwoofer%' OR
                     category_code LIKE '%appliances.kitchen.blender%' OR
                     category_code LIKE '%appliances.environment.vacuum%'	
				) THEN event_time END) AS last_sub_purchase_time,
		-- 16일 이전 행동 집계
		COUNT(CASE WHEN event_type='view' AND DATE(event_time) < '2019-11-16' THEN 1 END) AS pre_promo_view_cnt,
		COUNT(CASE WHEN event_type='purchase' AND DATE(event_time) < '2019-11-16' THEN 1 END) AS pre_promo_purchase_cnt,
		-- 16~17일 구매 건수
		COUNT(CASE WHEN event_type='purchase' AND DATE(event_time) IN ('2019-11-16', '2019-11-17') THEN 1 END) AS promo_purchase_cnt
	FROM v_ecommerce_behavior veb 
	WHERE DATE(event_time) != '2019-11-15'
	GROUP BY user_id
),
ranked_users AS (
	-- 2. VIP 식별을 위한 전체 유저 대상 누적 결제 금액 랭킹 백분위 계싼
	SELECT
		*,
		PERCENT_RANK() OVER (ORDER BY total_monetary DESC) AS monetary_rank_percent
	FROM user_raw_activity
)
-- 3. 최종 마트 조립
SELECT
	user_id,
	first_event_date,
	last_visit_date,
	total_purchase_cnt,
	total_monetary,
	-- 2개월 내에 메인 기기를 한 번이라도 샀는가? (1/0)
	CASE WHEN first_main_purchase_time IS NOT NULL THEN 1 ELSE 0 END AS purchased_main,
	-- 메인 기기를 산 '이후'에 서브 기기를 샀는가? (교차구매 락인)
	CASE WHEN last_sub_purchase_time > first_main_purchase_time THEN 1 ELSE 0 END AS purchased_sub_after_main,
	-- 단기 고단가 VIP (2회 이상 구매 & 결제액 상위 10% 이내) & VVIP (3회 이상 구매 & 결제액 상위 5% 이내)
	CASE WHEN total_purchase_cnt >= 2 AND monetary_rank_percent <= 0.05 THEN 1 ELSE 0 END AS is_high_value_user, -- 오류해결용
	CASE 
		WHEN total_purchase_cnt >= 3 AND monetary_rank_percent <= 0.03 THEN '1_VVIP'
		WHEN total_purchase_cnt >= 2 AND monetary_rank_percent <= 0.10 THEN '2_VIP'
		ELSE '3_General' 
	END AS vip_tier,
	monetary_rank_percent,
	-- 프로모션 전까지 구매를 안한 건수
	CASE WHEN pre_promo_view_cnt > 0 AND pre_promo_purchase_cnt = 0 THEN 1 ELSE 0 END AS view_only,
	-- 프로모션에 구매를 했는지
	CASE WHEN promo_purchase_cnt > 0 THEN 1 ELSE 0 END AS purchase_nov,
	promo_purchase_cnt
FROM ranked_users;


SELECT *
FROM mart_customer_segment;

SELECT 
    vip_tier,
    -- 1. 해당 등급의 전체 유저 수
    COUNT(user_id) AS total_user_count,
    -- 2. 프로모션 기간(11/16~17) 총 구매 수
    SUM(promo_purchase_cnt) AS sum_promo_purchases,
    -- 3. 평상시(그 외 기간) 총 구매 수 (전체 - 프로모션)
    SUM(total_purchase_cnt - promo_purchase_cnt) AS sum_normal_purchases,
    -- 4. 인당 평균 프로모션 구매 수
    ROUND(AVG(promo_purchase_cnt)::numeric, 2) AS avg_promo_purchases_per_user,
    -- 5. 인당 평균 평상시 구매 수
    ROUND(AVG(total_purchase_cnt - promo_purchase_cnt)::numeric, 2) AS avg_normal_purchases_per_user,
    -- 6. 프로모션 구매 비중 (%)
    ROUND((SUM(promo_purchase_cnt)::numeric / NULLIF(SUM(total_purchase_cnt), 0)) * 100, 1) AS promo_volume_share_pct
FROM mart_customer_segment
GROUP BY 1
ORDER BY 1;

-----------------------------------------------------------------
-- [추가] vvip, vip 세분화 분석위한 데이터 마트
DROP TABLE IF EXISTS mart_purchase_detail;
CREATE TABLE mart_purchase_detail AS 
SELECT 
    b.user_id,
    -- 기존 유저 세그먼트 정보 (VIP 티어, 신규 여부 등)
    m.vip_tier,
    m.view_only, -- 프로모션 전 대기 수요 여부
    m.purchase_nov, -- 11월 프로모션 구매 여부
    -- 상품 상세 정보
    b.event_time,
    b.category_code,
    b.brand,
    b.price,
    -- [신규 인사이트용] 시간/요일 정보 추출
    EXTRACT(DOW FROM b.event_time) AS day_of_week, -- 0(일)~6(토)
    CASE 
        WHEN EXTRACT(DOW FROM b.event_time) IN (0, 6) THEN 'Weekend' 
        ELSE 'Weekday' 
    END AS day_type,
    -- [신규 인사이트용] 프로모션 기간 여부
    CASE 
        WHEN b.event_time::date IN ('2019-11-16', '2019-11-17') THEN 'Promotion' 
        ELSE 'Normal_Day' 
    END AS period_type
FROM v_ecommerce_behavior b
-- 이전에 만든 유저 레벨 마트와 조인하여 세그먼트 정보를 가져옴
INNER JOIN mart_customer_segment m ON b.user_id = m.user_id
WHERE b.event_type = 'purchase'; -- 오직 '결제' 데이터만 추출하여 용량 최소화

SELECT *
FROM mart_purchase_detail;

----------------------------------------------------
-- vip 추가분석
DROP TABLE IF EXISTS mart_integrated_user_behavior;
CREATE TABLE mart_integrated_user_behavior AS 
WITH user_event_agg AS (
    -- 1. 유저별 원천 행동 및 시간 데이터 집계
    SELECT  
        user_id,
        MIN(event_time) AS first_view_time,
        MIN(CASE WHEN event_type = 'purchase' THEN event_time END) AS first_purchase_time,
        MAX(CASE WHEN event_type = 'purchase' THEN event_time END) AS last_purchase_time,
        COUNT(CASE WHEN event_type = 'view' THEN 1 END) AS view_cnt,
        COUNT(CASE WHEN event_type = 'cart' THEN 1 END) AS cart_cnt,
        COUNT(CASE WHEN event_type = 'purchase' THEN 1 END) AS purchase_cnt,
        SUM(CASE WHEN event_type = 'purchase' THEN price ELSE 0 END) AS total_monetary,
        -- 주말 구매 건수
        COUNT(CASE WHEN event_type = 'purchase' AND EXTRACT(DOW FROM event_time) IN (0, 6) THEN 1 END) AS weekend_purchase_cnt,
        COUNT(CASE WHEN event_type = 'purchase' 
               AND DATE(event_time) IN ('2019-11-16', '2019-11-17') THEN 1 END) AS promo_purchase_cnt,
        MAX(CASE WHEN event_type = 'purchase' 
             AND DATE(event_time) IN ('2019-11-16', '2019-11-17') THEN 1 ELSE 0 END) AS is_promo_purchaser  
    FROM v_ecommerce_behavior
    WHERE DATE(event_time) != '2019-11-15' -- 이상치 제외
    GROUP BY user_id
),
behavioral_metrics AS (
    -- 2. 심화 지표 계산 (분모 0 방지 처리가 중요)
    SELECT 
        *,
        -- [충동구매 지수] 첫 접속 ~ 첫 구매 소요 시간(분)
        ROUND(EXTRACT(EPOCH FROM (first_purchase_time - first_view_time)) / 60) AS impulse_buy_min,
        -- [체리피킹 지수] 구매 1건당 조회 횟수
        ROUND(view_cnt::numeric / NULLIF(purchase_cnt, 0), 1) AS cherry_picking_index,
        -- [장바구니 유기율] 1 - (구매수/장바구니수)
        ROUND(1 - (purchase_cnt::numeric / NULLIF(cart_cnt, 0)), 2) AS cart_abandonment_rate,
        -- [평균 재구매 주기] (마지막구매-처음구매) / (구매횟수-1)
        CASE 
            WHEN purchase_cnt >= 2 THEN 
                ROUND(EXTRACT(DAY FROM (last_purchase_time - first_purchase_time)) / (purchase_cnt - 1))
            ELSE NULL 
        END AS avg_repurchase_cycle_days,
        -- 결제액 백분위 랭킹
        PERCENT_RANK() OVER (ORDER BY total_monetary DESC) AS monetary_rank_percent,
        -- 최초 접속일이 프로모션 기간(11월 16일~17일)인지 확인하여 프로모션 신규 타겟을 식별합니다. (1/0)
        CASE WHEN DATE(first_view_time) IN ('2019-11-16', '2019-11-17') THEN 1 ELSE 0 END AS is_new_promo_user
    FROM user_event_agg
)
-- 3. 최종 통합 및 등급 부여
SELECT 
    user_id,
    view_cnt,
    cart_cnt,
    purchase_cnt,
    total_monetary,
    monetary_rank_percent,
    -- VIP 등급 정의 (검증된 변곡점 반영)
    CASE 
        WHEN purchase_cnt >= 3 AND monetary_rank_percent <= 0.03 THEN '1_VVIP'
        WHEN purchase_cnt >= 2 AND monetary_rank_percent <= 0.10 THEN '2_VIP'
        ELSE '3_General' 
    END AS vip_tier,
    is_new_promo_user,
    impulse_buy_min,
    cherry_picking_index,
    cart_abandonment_rate,
    avg_repurchase_cycle_days,
    ROUND(weekend_purchase_cnt::numeric / NULLIF(purchase_cnt, 0), 2) AS weekend_purchase_ratio,
    promo_purchase_cnt,
    is_promo_purchaser
FROM behavioral_metrics;

SELECT *
FROM mart_integrated_user_behavior;


--------------------------------------------------------------------------------------------------------

-- 장바구니 연관 분석 데이터 마트

--------------------------------------------------------------------------------------------------------
DROP TABLE IF EXISTS mart_market_basket_segmented

CREATE TABLE mart_market_basket_segmented AS 
WITH target_users AS (
	-- 등급별 전체 유저 모수 집계 (지지도 계산의 분모)
	SELECT
		vip_tier,
		COUNT(DISTINCT user_id) AS total_segment_user_cnt
	FROM mart_purchase_detail
	WHERE vip_tier IN ('1_VVIP', '2_VIP')
	GROUP BY vip_tier
),
user_item_metrix AS (
	-- 유저별 구매 카테고리 매핑 (중복 제거)
	SELECT DISTINCT
		vip_tier,
		user_id,
		category_code AS item_name
	FROM mart_purchase_detail
	WHERE vip_tier IN ('1_VVIP', '2_VIP')
),
item_support AS (
	-- 등급 내 상품별 구매 유저 수 집계 (신뢰도/향상도 계산의 분모)
	SELECT
		vip_tier,
		item_name,
		COUNT(DISTINCT user_id) AS item_user_cnt
	FROM user_item_metrix
	GROUP BY vip_tier, item_name
),
pair_counts AS (
	-- 등급 내 상품 조합(Pair) 추출
	SELECT
		a.vip_tier,
		a.item_name AS item_a,
		b.item_name AS item_b,
		COUNT(DISTINCT a.user_id) AS pair_user_cnt
	FROM user_item_metrix a
	JOIN user_item_metrix b
	ON a.user_id = b.user_id
	AND a.vip_tier = b.vip_tier
	AND a.item_name != b.item_name
	GROUP BY a.vip_tier, a.item_name, b.item_name
)
-- 통합 데이터 마트 생성
SELECT
	p.vip_tier,
	p.item_a,
	p.item_b,
	p.pair_user_cnt,
	tu.total_segment_user_cnt,
	sa.item_user_cnt AS item_a_user_cnt,
	sb.item_user_cnt AS item_b_user_cnt
FROM pair_counts p
JOIN target_users tu ON p.vip_tier = tu.vip_tier
JOIN item_support sa ON p.vip_tier = sa.vip_tier AND p.item_a = sa.item_name
JOIN item_support sb ON p.vip_tier = sb.vip_tier AND p.item_b = sb.item_name;

SELECT *
FROM mart_market_basket_segmented;

-----------------------------------------------------------------------------------------------------------------------

-- 월별 총 매출, 월별 총 주문 수, 일 평균 이용자 수, 일 평균 트래픽, 결제 전환율(CVR), 교차 구매 발생률, AOV, 주별 매출, 브랜드 순위, 주력상품 순위

-----------------------------------------------------------------------------------------------------------------------

-- 1. 대시보드 상단 KPI용 일별 통합 마트 생성
DROP TABLE IF EXISTS mart_overview_daily_kpi;

CREATE TABLE mart_overview_daily_kpi AS 
-- 트래픽 마트(모든 방문자)를 기준으로 잡고, 결제 마트를 이어 붙입니다.
SELECT 
    t.event_date AS base_date,
    t.dau AS daily_active_users,       -- 일일 순수 방문자 수 (CVR 분모)
    t.event_cnt AS daily_traffic_cnt,  -- 일일 총 이벤트 수 (서버 부하 지표)
    -- [결측치(NULL) 방지] 결제가 없는 날짜의 NULL 값을 0으로 치환하여 태블로 연산 에러 방지
    COALESCE(r.daily_pu, 0) AS daily_purchasers,           -- 일일 결제 유저 수 (CVR 분자, ARPPU 분모)
    COALESCE(r.daily_order_cnt, 0) AS daily_order_cnt,     -- 일일 총 주문(세션) 건수 (AOV 분모)
    COALESCE(r.daily_revenue, 0) AS daily_total_revenue    -- 일일 총 매출액 (AOV & ARPPU 분자)
FROM mart_daily_user_traffic t
LEFT JOIN mart_daily_revenue r 
  ON t.event_date = r.event_date;

-- 검증 쿼리
SELECT * FROM mart_overview_daily_kpi ORDER BY base_date;

-- 2. 대시보드 하단 브랜드/상품 랭킹용 마트 생성
DROP TABLE IF EXISTS mart_overview_product_rank;

CREATE TABLE mart_overview_product_rank AS
SELECT 
    DATE(event_time) AS base_date,
    brand,
    category_code AS category_name,
    -- mart_purchase_detail은 이미 결제(purchase) 데이터만 있으므로 단순히 세면 됩니다.
    COUNT(*) AS item_order_cnt, 
    SUM(price) AS item_revenue
FROM mart_purchase_detail
WHERE brand != 'Unknown' 
  AND category_code != 'Unassigned'
GROUP BY 1, 2, 3;

SELECT * FROM mart_overview_product_rank;


 -- 요일별 트래픽 프로모션 기간 평균 값으로 대치 후 확인
-- 평시 평균 값 구하기
WITH avg_event_cnt AS (
SELECT 
	ROUND(AVG(event_cnt), 2) AS avg_common_event
FROM mart_daily_user_traffic
WHERE event_date < '2019-11-15 00:00:00' OR event_date >= '2019-11-18 00:00:00'
)
SELECT 
	EXTRACT(DOW FROM mdut.event_date) AS week,
	ROUND(AVG(CASE WHEN mdut.event_date >= '2019-11-15 00:00:00' 
             AND mdut.event_date < '2019-11-18 00:00:00' THEN aec.avg_common_event ELSE mdut.event_cnt END), 2) AS re_event_cnt
FROM mart_daily_user_traffic mdut
CROSS JOIN avg_event_cnt aec 
GROUP BY week
ORDER BY week;


-- 시간별 매출
WITH hourly_revenue AS (
	SELECT
		DATE_TRUNC('hour', veb.event_time) AS event_date,
		SUM(veb.price) AS hourly_revenue,
		COUNT(DISTINCT veb.user_id) AS hourly_pu,
		COUNT(*) AS hourly_order_cnt
	FROM v_ecommerce_behavior veb
	WHERE veb.event_type = 'purchase'
	GROUP BY 1
)
SELECT
	mhut.event_time,
	COALESCE(dr.hourly_revenue, 0) AS hourly_revenue,
	COALESCE(dr.hourly_pu, 0) AS hourly_pu,
	COALESCE(dr.hourly_order_cnt, 0) AS hourly_order_cnt,
	mhut.hau
FROM mart_hourly_user_traffic mhut
LEFT JOIN hourly_revenue dr ON mhut.event_time = dr.event_date; 





